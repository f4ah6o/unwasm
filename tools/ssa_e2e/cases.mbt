///|
/// fixtures E（docs/ssa/fixtures.md §7.2）の定義。
///
/// Phase 4 の実装範囲（design.md §9, §12, §15 と phase4-plan）に合わせた区分:
/// - E01-E03, E06-E09: strict SSA で生成し native 実行（ssa_functions=1/fallback=0）。
/// - E04/E05: i64.const は Phase 4 で lower 対象になったため strict SSA で
///   生成・実行し、ビット保持をオラクルと比較する（Phase 2a/3 は fallback だった）。
/// - E10: Phase 4 で i32.rem_s が SSA 対象になったため strict 実行
///   （7 % 2 = 1）。未対応命令の代表は Phase 6 で float が適格になったため
///   飽和 trunc（`i32.trunc_sat_f32_s`、Phase 6 のホワイトリスト外）へ差し替え、
///   strict 拒否と非 strict フォールバックの 2 変種を維持する。
/// - E09: unreachable の trap 分類（exit 非ゼロ + stderr 文言 + オラクル一致）。
/// - E11-E16: Phase 2a（local.set/tee、select、drop、除算の正常・ゼロ除算 trap、
///   i64 除算）を strict SSA で生成・実行する。
/// - E17-E24: Phase 3（値返し if、block 脱出、loop の運搬引数と continue、
///   br_table dispatch、入れ子、多値ブロック、早期 return、if 内 unreachable）を
///   strict SSA で生成・実行する。多値は関数内ブロックの多値（関数結果は 1 値）で、
///   `TypeIdx` ブロック型を使う（E19 の loop 引数も同じ）。
/// - E25: E17-E24 に続く追加ケース。可変 local の状態を if の両枝で更新し、
///   if の後で読む state join（plan §7 の最重要リスク）を native 実行で確認する。
/// - E26/E27: 追加ケース。関数ラベルへの `br_if` / `br_table`（条件付き return。
///   design §6.4 の正常系）を native 実行で確認する。
/// - E32-E40: Phase 4（i32/i64 の全算術）。i64.const identity、i64 add/mul、
///   i32/i64 の div/rem 境界、シフト量 32/64 の mod 幅、clz/ctz/popcnt、
///   extend/wrap、符号比較、rotl/rotr を strict SSA で実行し、engine オラクルと
///   全セル一致することを確認する。期待値は Wasm 仕様から計算した固定値
///   （実行時に engine オラクルとも突き合わせる）。
/// - E41: SIMD S1 の最小縦断。`v128.const` 2 個 → `v128.xor` →
///   `i32x4.extract_lane 3` を i32 戻りの関数内で実行し、LE バイト順・lane 選択・
///   0xFD+LEB128 subopcode の decode を native 実行と engine オラクルで固定する。
///   v128 は関数境界に出さない（S1 の制約。docs/simd/constraints.md §5）。
/// - E42/E43: SIMD S2。E42 は v128 引数/戻り/local/xor を runner 呼び出しで
///   実測（engine は v128 を JS 境界で渡せないため、同演算の i32 戻り関数を
///   オラクルにする）。E43 は整数 lane 23 命令 + replace の隣接 lane 不変 +
///   splat の切り詰めを i64 チェックサムで 1 関数にまとめて実行する。
/// - E44: スカラー float（f32/f64 の二項 14・単項 14・比較 12・定数 2）。
///   f32+f64 を 1 関数で i64 チェックサムに畳み、定数は NaN payload と -0.0 の
///   ビット、min/max/copysign は ±0 の規則をビットで固定する。NaN は値種別
///   （`nan:f32`/`nan:f64`）で比較し、比較の NaN 意味論は別ケースで固定する。
/// - E45: 変換 22 命令を i64 チェックサムに畳み、trunc の NaN・範囲外 trap を
///   `trap:integer_overflow` 語彙でエンジンと比較する。P2-3 で境界（成功側の
///   下限・0.0 と、s/u × i32/i64 の NaN・下限外・上限相当）を追加する。
/// - E46/E46-store: Phase 7-memory-1 の基本 load 14 / store 9 命令。
///   offset/align/非アライン、little-endian、sub-width の符号拡張と truncate、
///   f32/f64 のビット保持（NaN payload・-0.0）、幅外バイトの非上書きを
///   i64 チェックサムで engine オラクルと比較する。
/// - E47: 基本 load/store の OOB trap・評価順。最終有効位置/1B 超過/幅超過/
///   巨大 offset/0 ページ、部分 store 失敗時のメモリ不変（Node の trap 後
///   メモリ読み + 生成 rt の checked wrapper の検査順）、同一アドレスへの
///   複数 store、load と store の順序、addr と val の評価順、未使用 load/store
///   の trap 保持を `trap:out_of_bounds` / `trap:divide_by_zero` で比較する。
/// - E51: SIMD S4a の v128 論理・bitselect・shuffle/swizzle 7 命令
///   （`v128.not` / `v128.and` / `v128.andnot` / `v128.or` / `v128.bitselect` /
///   `i8x16.shuffle` / `i8x16.swizzle`）。data 不要の 1 関数で既知パターンに
///   適用し、結果を extract_lane で取り出して順序依存の i64 チェックサムへ
///   畳んで engine オラクルと比較する（shuffle は即値 0/15/16/31 による
///   2 入力からの lane 選択、swizzle は index 0..15 と範囲外 index の 0 埋め）。

///|
enum CaseMode {
  /// strict SSA で生成する（生成物は新経路）。
  Strict
  /// 非 strict。対象関数は Legacy へフォールバックする（Phase 2 ゲーティング）。
  Fallback
  /// strict で TranspileError。生成物を書かない。
  StrictReject
}

///|
struct E2eCase {
  id : String
  fixture : String
  title : String
  bytes : Bytes
  mode : CaseMode
  /// Node engine オラクルへ渡す引数（fixtures §7.1.5 の spec 形式）。
  arg_specs : Array[String]
  expected_status : String // "ok" | "trap"
  expected_value : String // "i32:0x.." / "i64:0x.." / "void" / "trap:<kind>"
  expected_ssa_functions : Int32
  expected_fallback : Int32
  /// フォールバック理由（key の部分一致。fixtures §9-5 の `<mnemonic>@<idx>`）。
  expected_reason : String?
  /// strict 拒否時の TranspileError メッセージ部分一致。
  expected_error : String?
}

///|
/// E43 の主ベクタ V。i32x4 = [0x80000000, 0xFFFFFFFF, 0x00000001, 0x7FFFFFFF]
/// をリトルエンディアンで並べた 16 バイト。同じビット列を i8x16 / i16x8 /
/// i64x2 としても解釈し、符号拡張・bitmask・all_true の境界を 1 本で検査する。
fn e2e_e43_v() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0x01, 0x00, 0x00, 0x00, 0xFF,
    0xFF, 0xFF, 0x7F,
  ]
}

///|
/// E43 のゼロベクタ（all_true / any_true / bitmask の 0 側境界）。
fn e2e_e43_z() -> Array[Int32] {
  [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
}

///|
/// E43: `v128.const`（0xFD 0x0C + 16 バイト LE）を積む。
fn e2e_e43_const(b : Array[Int32], bytes : Array[Int32]) -> Unit {
  b.append([0xFD, 0x0C])
  b.append(bytes)
}

///|
/// E43 のチェックサム畳み込み。スタック `[acc(i64), v]` を
/// `acc + v * 131` にする（i32 の値は `i64.extend_i32_s` で符号拡張）。
/// 各命令の結果を 1 個ずつ i64 のチェックサムへ混ぜるため、1 lane の
/// 取り違えでも最終値が変わる。
fn e2e_e43_acc(b : Array[Int32], value_is_i64 : Bool) -> Unit {
  if !value_is_i64 {
    b.push(0xAC) // i64.extend_i32_s
  }
  b.push(0x42) // i64.const
  b.append(e2e_sleb64(131L))
  b.push(0x7E) // i64.mul
  b.push(0x7C) // i64.add
}

///|
/// E43: 整数 lane 23 命令を 1 関数で実行し、i64 チェックサムを返す body。
/// 命令ごとの期待値（wasm 仕様の手計算）:
///   i8x16: extract_s 3 = 0xFFFFFF80 / extract_u 3 = 0x80 /
///          extract_s 7 = -1 / extract_u 7 = 0xFF / replace 0 = 0x41 /
///          splat 0x41 lane15 = 0x41 / bitmask V = 0x70F8 / all_true V = 0
///   i16x8: extract_s 1 = 0xFFFF8000 / extract_u 1 = 0x8000 /
///          extract_s 2 = -1 / replace 0 = 0x1234 / splat 0x1234 lane7 = 0x1234 /
///          bitmask V = 0x4E / all_true V = 0
///   i32x4: extract 0 = 0x80000000 / extract 2 = 1 / replace 1 = 0x41 /
///          splat 0x41 lane3 = 0x41 / bitmask V = 3 / all_true V = 1
///   i64x2: extract 0 = 0xFFFFFFFF80000000 / extract 1 = 0x7FFFFFFF00000001 /
///          replace 0 = 0x1122334455667788 / splat lane1 = 0x1122334455667788 /
///          bitmask V = 1 / all_true V = 1
///   v128.any_true V = 1 / any_true Z = 0 / all_true Z = 0 / bitmask Z = 0
///   replace の隣接 lane 不変（R8 lane15 / R16 lane1 / R32 lane0,2,3 /
///   R64 lane1 を置換前後で引き算して 0）と、splat の下位ビット切り詰め
///   （i8x16.splat(0x1AB)=0xAB、i16x8.splat(0x11234)=0x1234）も直接検査する。
fn e2e_e43_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.push(0x42) // i64.const 0
  b.append(e2e_sleb64(0L))
  // --- i8x16 ---
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x15, 0x03]) // extract_lane_s 3
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x16, 0x03]) // extract_lane_u 3
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x15, 0x07]) // extract_lane_s 7
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x16, 0x07]) // extract_lane_u 7
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.push(0x41) // i32.const 0x41
  b.append(e2e_sleb64(0x41L))
  b.append([0xFD, 0x17, 0x00]) // replace_lane 0
  b.append([0xFD, 0x16, 0x00]) // extract_lane_u 0
  e2e_e43_acc(b, false)
  // replace lane0 の隣接 lane（15）不変: R8 lane15 - V lane15 = 0
  e2e_e43_const(b, e2e_e43_v())
  b.push(0x41)
  b.append(e2e_sleb64(0x41L))
  b.append([0xFD, 0x17, 0x00]) // replace_lane 0
  b.append([0xFD, 0x16, 0x0F]) // R8 lane15
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x16, 0x0F]) // V lane15
  b.append([0x6B]) // i32.sub
  e2e_e43_acc(b, false)
  b.push(0x41) // i32.const 0x41
  b.append(e2e_sleb64(0x41L))
  b.append([0xFD, 0x0F]) // i8x16.splat
  b.append([0xFD, 0x16, 0x0F]) // extract_lane_u 15
  e2e_e43_acc(b, false)
  // splat の切り詰め: i32 0x1AB → i8 lane は下位 8bit 0xAB
  b.push(0x41) // i32.const 0x1AB
  b.append(e2e_sleb64(0x1ABL))
  b.append([0xFD, 0x0F]) // i8x16.splat
  b.append([0xFD, 0x16, 0x00]) // extract_lane_u 0
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x64]) // i8x16.bitmask
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x63]) // i8x16.all_true
  e2e_e43_acc(b, false)
  // --- i16x8 ---
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x18, 0x01]) // extract_lane_s 1
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x19, 0x01]) // extract_lane_u 1
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x18, 0x02]) // extract_lane_s 2
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.push(0x41) // i32.const 0x1234
  b.append(e2e_sleb64(0x1234L))
  b.append([0xFD, 0x1A, 0x00]) // replace_lane 0
  b.append([0xFD, 0x19, 0x00]) // extract_lane_u 0
  e2e_e43_acc(b, false)
  // replace lane0 の隣接 lane（1）不変: R16 lane1 - V lane1 = 0
  e2e_e43_const(b, e2e_e43_v())
  b.push(0x41)
  b.append(e2e_sleb64(0x1234L))
  b.append([0xFD, 0x1A, 0x00]) // replace_lane 0
  b.append([0xFD, 0x19, 0x01]) // R16 lane1
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x19, 0x01]) // V lane1
  b.append([0x6B]) // i32.sub
  e2e_e43_acc(b, false)
  b.push(0x41) // i32.const 0x1234
  b.append(e2e_sleb64(0x1234L))
  b.append([0xFD, 0x10]) // i16x8.splat
  b.append([0xFD, 0x19, 0x07]) // extract_lane_u 7
  e2e_e43_acc(b, false)
  // splat の切り詰め: i32 0x11234 → i16 lane は下位 16bit 0x1234
  b.push(0x41) // i32.const 0x11234
  b.append(e2e_sleb64(0x11234L))
  b.append([0xFD, 0x10]) // i16x8.splat
  b.append([0xFD, 0x19, 0x07]) // extract_lane_u 7
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x84, 0x01]) // i16x8.bitmask（subopcode 0x84 の LEB128）
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x83, 0x01]) // i16x8.all_true
  e2e_e43_acc(b, false)
  // --- i32x4 ---
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x1B, 0x00]) // extract_lane 0
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x1B, 0x02]) // extract_lane 2
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.push(0x41) // i32.const 0x41
  b.append(e2e_sleb64(0x41L))
  b.append([0xFD, 0x1C, 0x01]) // replace_lane 1
  b.append([0xFD, 0x1B, 0x01]) // extract_lane 1
  e2e_e43_acc(b, false)
  // replace lane1 の隣接 lane（0/2/3）不変: R32 laneN - V laneN = 0
  for lane in [0, 2, 3] {
    e2e_e43_const(b, e2e_e43_v())
    b.push(0x41)
    b.append(e2e_sleb64(0x41L))
    b.append([0xFD, 0x1C, 0x01]) // replace_lane 1
    b.append([0xFD, 0x1B, lane]) // R32 lane
    e2e_e43_const(b, e2e_e43_v())
    b.append([0xFD, 0x1B, lane]) // V lane
    b.append([0x6B]) // i32.sub
    e2e_e43_acc(b, false)
  }
  b.push(0x41) // i32.const 0x41
  b.append(e2e_sleb64(0x41L))
  b.append([0xFD, 0x11]) // i32x4.splat
  b.append([0xFD, 0x1B, 0x03]) // extract_lane 3
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0xA4, 0x01]) // i32x4.bitmask
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0xA3, 0x01]) // i32x4.all_true
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x53]) // v128.any_true
  e2e_e43_acc(b, false)
  // --- i64x2 ---
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x1D, 0x00]) // extract_lane 0
  e2e_e43_acc(b, true)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x1D, 0x01]) // extract_lane 1
  e2e_e43_acc(b, true)
  e2e_e43_const(b, e2e_e43_v())
  b.push(0x42) // i64.const 0x1122334455667788
  b.append(e2e_sleb64(0x1122334455667788L))
  b.append([0xFD, 0x1E, 0x00]) // replace_lane 0
  b.append([0xFD, 0x1D, 0x00]) // extract_lane 0
  e2e_e43_acc(b, true)
  // replace lane0 の隣接 lane（1）不変: R64 lane1 - V64 lane1 = 0
  e2e_e43_const(b, e2e_e43_v())
  b.push(0x42)
  b.append(e2e_sleb64(0x1122334455667788L))
  b.append([0xFD, 0x1E, 0x00]) // replace_lane 0
  b.append([0xFD, 0x1D, 0x01]) // R64 lane1
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0x1D, 0x01]) // V64 lane1
  b.append([0x7D]) // i64.sub
  e2e_e43_acc(b, true)
  b.push(0x42) // i64.const 0x1122334455667788
  b.append(e2e_sleb64(0x1122334455667788L))
  b.append([0xFD, 0x12]) // i64x2.splat
  b.append([0xFD, 0x1D, 0x01]) // extract_lane 1
  e2e_e43_acc(b, true)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0xC4, 0x01]) // i64x2.bitmask
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_v())
  b.append([0xFD, 0xC3, 0x01]) // i64x2.all_true
  e2e_e43_acc(b, false)
  // --- ゼロベクタの境界 ---
  e2e_e43_const(b, e2e_e43_z())
  b.append([0xFD, 0x63]) // i8x16.all_true
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_z())
  b.append([0xFD, 0x53]) // v128.any_true
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_z())
  b.append([0xFD, 0xA4, 0x01]) // i32x4.bitmask
  e2e_e43_acc(b, false)
  e2e_e43_const(b, e2e_e43_z())
  b.append([0xFD, 0xC3, 0x01]) // i64x2.all_true
  e2e_e43_acc(b, false)
  b
}

///|
/// E44/E45 のチェックサム: スタック `[acc(i64), k(i64)]` に `acc * 1000003 + k`
/// を残す（値を 1 個ずつ畳み込む。op の取り違えで必ず最終値が変わる）。
fn e2e_e44_mix(b : Array[Int32]) -> Unit {
  b.push(0x42) // i64.const 1000003
  b.append(e2e_sleb64(1000003L))
  b.push(0x7E) // i64.mul
  b.push(0x7C) // i64.add
}

///|
/// f32 結果をビット（i32）としてチェックサムへ畳む:
/// `i32.reinterpret_f32` → `i64.extend_i32_u` → mix。
fn e2e_e44_acc_f32(b : Array[Int32]) -> Unit {
  b.push(0xBC)
  b.push(0xAD)
  e2e_e44_mix(b)
}

///|
/// f64 結果をビット（i64）として畳む: `i64.reinterpret_f64` → mix。
fn e2e_e44_acc_f64(b : Array[Int32]) -> Unit {
  b.push(0xBD)
  e2e_e44_mix(b)
}

///|
/// i32 結果（比較の 0/1）を符号拡張して畳む: `i64.extend_i32_s` → mix。
fn e2e_e44_acc_i32(b : Array[Int32]) -> Unit {
  b.push(0xAC)
  e2e_e44_mix(b)
}

///|
/// E44 の正常系 body: f32(a,b) と f64(c,d) の全 40 演算（二項 14・単項 14・
/// 比較 12）と定数 2 を 1 個ずつ i64 チェックサムへ畳む関数。
/// 引数は (f32 a, f32 b, f64 c, f64 d)。f32.const / f64.const は NaN payload と
/// -0.0 のビット保持を直接 checksum で検証し、min/max/copysign は ±0 の
/// wasm 規則（min(-0,+0)=-0、max(-0,+0)=+0）を定数同士で検証する。
fn e2e_e44_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.push(0x42) // i64.const 0（acc）
  b.append(e2e_sleb64(0L))
  // f32.const のビット保持（NaN payload 0x7FC00001、-0.0 0x80000000）。
  e2e_f32_const(b, 0x7FC00001)
  e2e_e44_acc_f32(b)
  e2e_f32_const(b, 0x80000000)
  e2e_e44_acc_f32(b)
  // f64.const のビット保持（NaN payload 0x7FF8000000000001、-0.0）。
  e2e_f64_const(b, 0x7FF8000000000001L)
  e2e_e44_acc_f64(b)
  e2e_f64_const(b, 0x8000000000000000L)
  e2e_e44_acc_f64(b)
  // f32 二項 7（local 0 = a, local 1 = b）。
  for op in [0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98] {
    b.push(0x20)
    b.push(0x00)
    b.push(0x20)
    b.push(0x01)
    b.push(op)
    e2e_e44_acc_f32(b)
  }
  // f32 単項 7（local 0）。
  for op in [0x8B, 0x8C, 0x8D, 0x8E, 0x8F, 0x90, 0x91] {
    b.push(0x20)
    b.push(0x00)
    b.push(op)
    e2e_e44_acc_f32(b)
  }
  // f32 比較 6（結果 i32）。
  for op in [0x5B, 0x5C, 0x5D, 0x5E, 0x5F, 0x60] {
    b.push(0x20)
    b.push(0x00)
    b.push(0x20)
    b.push(0x01)
    b.push(op)
    e2e_e44_acc_i32(b)
  }
  // f64 二項 7（local 2 = c, local 3 = d）。
  for op in [0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6] {
    b.push(0x20)
    b.push(0x02)
    b.push(0x20)
    b.push(0x03)
    b.push(op)
    e2e_e44_acc_f64(b)
  }
  // f64 単項 7（local 2）。
  for op in [0x99, 0x9A, 0x9B, 0x9C, 0x9D, 0x9E, 0x9F] {
    b.push(0x20)
    b.push(0x02)
    b.push(op)
    e2e_e44_acc_f64(b)
  }
  // f64 比較 6。
  for op in [0x61, 0x62, 0x63, 0x64, 0x65, 0x66] {
    b.push(0x20)
    b.push(0x02)
    b.push(0x20)
    b.push(0x03)
    b.push(op)
    e2e_e44_acc_i32(b)
  }
  // ±0 の min/max/copysign 規則（定数同士）。
  e2e_f32_const(b, 0x80000000) // -0.0
  e2e_f32_const(b, 0x00000000) // +0.0
  b.push(0x96) // f32.min → -0.0
  e2e_e44_acc_f32(b)
  e2e_f32_const(b, 0x80000000)
  e2e_f32_const(b, 0x00000000)
  b.push(0x97) // f32.max → +0.0
  e2e_e44_acc_f32(b)
  e2e_f32_const(b, 0x3FC00000) // 1.5
  e2e_f32_const(b, 0x80000000) // -0.0
  b.push(0x98) // f32.copysign → -1.5
  e2e_e44_acc_f32(b)
  e2e_f64_const(b, 0x8000000000000000L)
  e2e_f64_const(b, 0x0000000000000000L)
  b.push(0xA4) // f64.min → -0.0
  e2e_e44_acc_f64(b)
  e2e_f64_const(b, 0x8000000000000000L)
  e2e_f64_const(b, 0x0000000000000000L)
  b.push(0xA5) // f64.max → +0.0
  e2e_e44_acc_f64(b)
  e2e_f64_const(b, 0x3FF8000000000000L) // 1.5
  e2e_f64_const(b, 0x8000000000000000L)
  b.push(0xA6) // f64.copysign → -1.5
  e2e_e44_acc_f64(b)
  b
}

///|
/// E44 の NaN 比較 body: f32(a,b) と f64(c,d) の 12 比較を重み付き i32 マスクへ
/// 畳む。NaN との eq/lt/gt/le/ge は false、ne は true になることを固定する。
fn e2e_e44_nan_cmp_body() -> Array[Int32] {
  let b : Array[Int32] = [0x41, 0x00] // i32.const 0
  let weights = [1, 2, 4, 8, 16, 32]
  for i, op in [0x5B, 0x5C, 0x5D, 0x5E, 0x5F, 0x60] {
    b.push(0x20)
    b.push(0x00)
    b.push(0x20)
    b.push(0x01)
    b.push(op)
    b.push(0x41)
    b.push(weights[i].to_int())
    b.push(0x6C) // i32.mul
    b.push(0x6A) // i32.add
  }
  for i, op in [0x61, 0x62, 0x63, 0x64, 0x65, 0x66] {
    b.push(0x20)
    b.push(0x02)
    b.push(0x20)
    b.push(0x03)
    b.push(op)
    b.push(0x41)
    b.push(weights[i].to_int())
    b.push(0x6C)
    b.push(0x6A)
  }
  b
}

///|
/// E45 の変換 body: (i32 a, i64 b, f32 x, f64 y) の 22 変換を i64 チェックサムへ
/// 畳む。trunc の入力は範囲内（x = 3.75、y = 3.75）で trap しない。
fn e2e_e45_conv_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.push(0x42) // i64.const 0（acc）
  b.append(e2e_sleb64(0L))
  // f32.convert_i32_s/u, f32.convert_i64_s/u
  b.append([0x20, 0x00, 0xB2])
  e2e_e44_acc_f32(b)
  b.append([0x20, 0x00, 0xB3])
  e2e_e44_acc_f32(b)
  b.append([0x20, 0x01, 0xB4])
  e2e_e44_acc_f32(b)
  b.append([0x20, 0x01, 0xB5])
  e2e_e44_acc_f32(b)
  // f64.convert_i32_s/u, f64.convert_i64_s/u
  b.append([0x20, 0x00, 0xB7])
  e2e_e44_acc_f64(b)
  b.append([0x20, 0x00, 0xB8])
  e2e_e44_acc_f64(b)
  b.append([0x20, 0x01, 0xB9])
  e2e_e44_acc_f64(b)
  b.append([0x20, 0x01, 0xBA])
  e2e_e44_acc_f64(b)
  // i32.trunc_f32_s/u, i32.trunc_f64_s/u
  b.append([0x20, 0x02, 0xA8])
  e2e_e44_acc_i32(b)
  b.append([0x20, 0x02, 0xA9])
  e2e_e44_acc_i32(b)
  b.append([0x20, 0x03, 0xAA])
  e2e_e44_acc_i32(b)
  b.append([0x20, 0x03, 0xAB])
  e2e_e44_acc_i32(b)
  // i64.trunc_f32_s/u, i64.trunc_f64_s/u
  b.append([0x20, 0x02, 0xAE])
  e2e_e44_mix(b)
  b.append([0x20, 0x02, 0xAF])
  e2e_e44_mix(b)
  b.append([0x20, 0x03, 0xB0])
  e2e_e44_mix(b)
  b.append([0x20, 0x03, 0xB1])
  e2e_e44_mix(b)
  // demote/promote
  b.append([0x20, 0x03, 0xB6])
  e2e_e44_acc_f32(b)
  b.append([0x20, 0x02, 0xBB])
  e2e_e44_acc_f64(b)
  // reinterpret 4 種
  b.append([0x20, 0x02, 0xBC])
  e2e_e44_acc_i32(b)
  b.append([0x20, 0x03, 0xBD])
  e2e_e44_mix(b)
  b.append([0x20, 0x00, 0xBE])
  e2e_e44_acc_f32(b)
  b.append([0x20, 0x01, 0xBF])
  e2e_e44_acc_f64(b)
  b
}

// ---------------------------------------------------------------------------
// Phase 7-memory-1: 基本 load/store（E46）と OOB/順序（E47）。
// ---------------------------------------------------------------------------

///|
/// 最小の i32.const（SLEB128、アドレス・値の埋め込み用）。
fn e2e_i32_const(b : Array[Int32], v : Int32) -> Unit {
  b.push(0x41)
  b.append(e2e_sleb64(v.to_int64()))
}

///|
/// 最小の i64.const（SLEB128）。
fn e2e_i64_const(b : Array[Int32], v : Int64) -> Unit {
  b.push(0x42)
  b.append(e2e_sleb64(v))
}

///|
/// `i32.const addr; <load op> align offset` を積む。`op` は wasm の load
/// オペコード（0x28-0x35）、`align` は log2 指数、`offset` は u32。
fn e2e_mem_load(
  b : Array[Int32],
  op : Int32,
  addr : Int32,
  align : Int32,
  offset : Int32,
) -> Unit {
  e2e_i32_const(b, addr)
  b.push(op)
  b.push(align)
  b.append(e2e_uleb(offset))
}

///|
/// `i32.const addr; i32.const val; <store op> align offset` を積む。
fn e2e_mem_store_i32(
  b : Array[Int32],
  op : Int32,
  addr : Int32,
  val : Int32,
  align : Int32,
  offset : Int32,
) -> Unit {
  e2e_i32_const(b, addr)
  e2e_i32_const(b, val)
  b.push(op)
  b.push(align)
  b.append(e2e_uleb(offset))
}

///|
/// `i32.const addr; i64.const val; <store op> align offset` を積む。
fn e2e_mem_store_i64(
  b : Array[Int32],
  op : Int32,
  addr : Int32,
  val : Int64,
  align : Int32,
  offset : Int32,
) -> Unit {
  e2e_i32_const(b, addr)
  e2e_i64_const(b, val)
  b.push(op)
  b.push(align)
  b.append(e2e_uleb(offset))
}

///|
/// E46 のデータ。offset 0 に 32 バイトの既知パターン:
/// `[0..7]  = EF CD AB 89 67 45 23 01`（i32/i64 の little-endian と符号）
/// `[8..15] = 10 20 30 40 50 60 70 80`（unaligned / offset 用）
/// `[16..19] = 01 00 C0 7F`（f32 = 0x7FC00001）
/// `[20..23] = 00 00 00 00`（f32 = +0.0）
/// `[24..31] = 00 00 00 00 00 00 00 80`（f64 = -0.0）
/// `[32..65] = 0x5A`（sub-width store の非上書き検査用センチネル）
fn e2e_e46_data() -> Array[Int32] {
  let d : Array[Int32] = [
    0xEF, 0xCD, 0xAB, 0x89, 0x67, 0x45, 0x23, 0x01, 0x10, 0x20, 0x30, 0x40, 0x50,
    0x60, 0x70, 0x80, 0x01, 0x00, 0xC0, 0x7F, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x80,
  ]
  while d.length() < 66 {
    d.push(0x5A)
  }
  d
}

///|
/// E46 の load 14 命令: データを各幅・符号で読み、値を i64 チェックサム
/// （acc * 1000003 + k）へ畳む。i32 値は signed は `i64.extend_i32_s`、
/// unsigned は `i64.extend_i32_u` で拡張して符号差を最終値に出す。
fn e2e_e46_load_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L) // acc
  // i32.load（full / unaligned / offset）
  e2e_mem_load(b, 0x28, 0, 2, 0)
  b.push(0xAD) // i64.extend_i32_u
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x28, 4, 2, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x28, 1, 0, 0) // 非アライン（addr=1）
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x28, 4, 2, 2) // offset=2
  b.push(0xAD)
  e2e_e44_mix(b)
  // i32 sub-width（s/u）
  e2e_mem_load(b, 0x2C, 0, 0, 0) // i32.load8_s
  b.push(0xAC) // i64.extend_i32_s
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2D, 0, 0, 0) // i32.load8_u
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2E, 0, 1, 0) // i32.load16_s
  b.push(0xAC)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2F, 0, 1, 0) // i32.load16_u
  b.push(0xAD)
  e2e_e44_mix(b)
  // i64 / i64 sub-width
  e2e_mem_load(b, 0x29, 0, 3, 0) // i64.load
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x30, 0, 0, 0) // i64.load8_s
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x31, 0, 0, 0) // i64.load8_u
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x32, 0, 1, 0) // i64.load16_s
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x33, 0, 1, 0) // i64.load16_u
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x34, 0, 2, 0) // i64.load32_s
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x35, 0, 2, 0) // i64.load32_u
  e2e_e44_mix(b)
  // float はビットで畳む（f32 = i32.reinterpret_f32 → extend_u、f64 = reinterpret）
  e2e_mem_load(b, 0x2A, 16, 2, 0) // f32.load（0x7FC00001）
  b.push(0xBC) // i32.reinterpret_f32
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2B, 24, 3, 0) // f64.load（-0.0）
  b.push(0xBD) // i64.reinterpret_f64
  e2e_e44_mix(b)
  b
}

///|
/// E46 の store 9 命令 + 読み戻し。sub-width store の truncate、little-endian、
/// offset/非アライン、幅外バイトを壊さないこと（データの 0x5A センチネル）を
/// 1 個の i64 チェックサムへ畳む。
fn e2e_e46_store_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L) // acc
  // full store
  e2e_mem_store_i32(b, 0x36, 0, 0xDEADBEEF, 2, 0) // i32.store
  e2e_mem_store_i64(b, 0x37, 8, 0x1122334455667788L, 3, 0) // i64.store
  e2e_i32_const(b, 16)
  e2e_f32_const(b, 0x7FC00002) // NaN payload
  b.append([0x38, 2, 0]) // f32.store
  e2e_i32_const(b, 20)
  e2e_f64_const(b, 0x8000000000000001L) // -NaN payload 1
  b.append([0x39, 3, 0]) // f64.store
  // sub-width store（truncate）
  e2e_mem_store_i32(b, 0x3A, 40, 0x1AB, 0, 0) // i32.store8 → 0xAB
  e2e_mem_store_i32(b, 0x3B, 42, 0x12345, 1, 0) // i32.store16 → 0x2345
  e2e_mem_store_i64(b, 0x3C, 44, 0x1FFL, 0, 0) // i64.store8 → 0xFF
  e2e_mem_store_i64(b, 0x3D, 46, 0x1ABCDL, 1, 0) // i64.store16 → 0xABCD
  e2e_mem_store_i64(b, 0x3E, 48, 0x1122334489ABCDEFL, 2, 0) // i64.store32
  // offset=1 の非アライン store（addr=60 → 61..64 を書く）
  e2e_mem_store_i32(b, 0x36, 60, 0x0A0B0C0D, 0, 1)
  // 読み戻し（full / float ビット / sub-width / 非上書き）
  e2e_mem_load(b, 0x28, 0, 2, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x29, 8, 3, 0)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x28, 16, 2, 0) // f32 ビットを i32 として読む
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x29, 20, 3, 0) // f64 ビットを i64 として読む
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2D, 40, 0, 0) // 0xAB
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2D, 41, 0, 0) // 0x5A（store8 の外）
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2F, 42, 1, 0) // 0x2345
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2D, 44, 0, 0) // 0xFF
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2D, 45, 0, 0) // 0x5A（store16 の外）
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2F, 46, 1, 0) // 0xABCD
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x35, 48, 2, 0) // 0x89ABCDEF
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2D, 52, 0, 0) // 0x5A（store32 の外）
  b.push(0xAD)
  e2e_e44_mix(b)
  // offset store（61..64）の外側と LE
  e2e_mem_load(b, 0x2D, 60, 0, 0) // 0x5A
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2D, 61, 0, 0) // 0x0D
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2D, 64, 0, 0) // 0x0A
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2D, 65, 0, 0) // 0x5A
  b.push(0xAD)
  e2e_e44_mix(b)
  // 実際の f32.load / f64.load でビットを読む
  e2e_mem_load(b, 0x2A, 16, 2, 0)
  b.push(0xBC)
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x2B, 20, 3, 0)
  b.push(0xBD)
  e2e_e44_mix(b)
  b
}

///|
/// E47 の単発 load ケース body。
fn e2e_e47_load_body(
  op : Int32,
  addr : Int32,
  align : Int32,
  offset : Int32,
) -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_mem_load(b, op, addr, align, offset)
  b
}

///|
/// E47: 部分 store 失敗時のメモリ不変。65534 への store8（成功）の後、
/// 65533 への i32.store（65533+4 > 65536）で trap する。成功した store8 の
/// 0x11 だけが残り、OOB store は 1 バイトも書かないことを Node オラクルの
/// trap 後メモリ読みで確認する（runner 側は trap 語彙のみ）。
fn e2e_e47_partial_store_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_mem_store_i32(b, 0x3A, 65534, 0x11, 0, 0) // store8 成功
  e2e_mem_store_i32(b, 0x36, 65533, 1, 2, 0) // OOB i32.store → trap
  e2e_i32_const(b, 0)
  b
}

///|
/// E47: 同一アドレスへの複数 store の順序。store(0,1) → store(0,2) → load(0)
/// は 2 を返す（上書き順）。
fn e2e_e47_store_order_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_mem_store_i32(b, 0x36, 0, 1, 2, 0)
  e2e_mem_store_i32(b, 0x36, 0, 2, 2, 0)
  e2e_mem_load(b, 0x28, 0, 2, 0)
  b
}

///|
/// E47: load と store の順序。store(0,7) → load → store(0,9) → load を
/// i64 チェックサムへ畳む（load が store を跨いで移動しないこと）。
fn e2e_e47_load_store_order_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  e2e_mem_store_i32(b, 0x36, 0, 7, 2, 0)
  e2e_mem_load(b, 0x28, 0, 2, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_store_i32(b, 0x36, 0, 9, 2, 0)
  e2e_mem_load(b, 0x28, 0, 2, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  b
}

///|
/// E47: 評価順 addr → val。addr = 1 / 0（trap）を先に評価し、val 側の
/// OOB load（addr 65536）より先に divide_by_zero になることを確認する。
/// lower が val を先に評価すると out_of_bounds になり、このケースで検出する。
fn e2e_e47_order_addr_before_val_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 1)
  e2e_i32_const(b, 0)
  b.push(0x6D) // i32.div_s（addr）
  e2e_mem_load(b, 0x28, 65536, 2, 0) // val（OOB load）
  b.append([0x36, 2, 0]) // i32.store
  e2e_i32_const(b, 0)
  b
}

///|
/// E47: store の境界検査より前にオペランド評価が完了すること。addr は OOB の
/// 定数 65536、val = 1 / 0 の trap なので、期待 trap は divide_by_zero
/// （store の OOB ではない）。
fn e2e_e47_order_value_trap_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 65536) // addr（境界外だがまだ trap しない）
  e2e_i32_const(b, 1)
  e2e_i32_const(b, 0)
  b.push(0x6D) // val = 1 / 0（trap）
  b.append([0x36, 2, 0]) // i32.store
  e2e_i32_const(b, 0)
  b
}

///|
/// E47: 未使用 load の trap 保持。OOB load の結果を drop しても削除されない。
fn e2e_e47_oob_load_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_mem_load(b, 0x28, 65536, 2, 0)
  b.push(0x1A) // drop
  e2e_i32_const(b, 0)
  b
}

///|
/// E47: 未使用 store の trap 保持。OOB store は結果を持たないが削除されない。
fn e2e_e47_oob_store_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_mem_store_i32(b, 0x36, 65536, 1, 2, 0)
  e2e_i32_const(b, 0)
  b
}

///|
/// E47: if の両枝で同一アドレスへ store し、join 後に load する（region 内の
/// メモリ op の lower と DFS 順、状態 join を native で確認する）。
fn e2e_e47_mem_in_if_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.append([0x20, 0x00]) // local.get 0（cond）
  b.append([0x04, 0x40]) // if（empty）
  e2e_mem_store_i32(b, 0x36, 0, 11, 2, 0)
  b.push(0x05) // else
  e2e_mem_store_i32(b, 0x36, 0, 22, 2, 0)
  b.push(0x0B) // end
  e2e_mem_load(b, 0x28, 0, 2, 0)
  b
}

///|
/// E47: loop 本体で `mem[0] = i` を 3 回 store し（i=0,1,2）、脱出後に load する。
/// ループを跨ぐ hoist/sink をしないこと（毎反復 source order）を確認する。
fn e2e_e47_mem_in_loop_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.append([0x03, 0x40]) // loop（empty）
  e2e_i32_const(b, 0)
  b.append([0x20, 0x00]) // local.get 0（i）
  b.append([0x36, 0x02, 0x00]) // i32.store
  b.append([0x20, 0x00, 0x41, 0x01, 0x6A, 0x22, 0x00]) // i = i + 1
  b.append([0x41, 0x03, 0x49]) // i32.lt_u（i < 3）
  b.append([0x0D, 0x00]) // br_if 0（loop continue）
  b.push(0x0B) // end loop
  e2e_mem_load(b, 0x28, 0, 2, 0)
  b
}

// ---------------------------------------------------------------------------
// SIMD S3a: v128.load / v128.store（E48）。
// ---------------------------------------------------------------------------

///|
/// E48: 0 から 15 個の連番バイト（`v128.const` のパターンと data の先頭 16B に
/// 使う）。`start` を変えると 16..31 / 32..47 / 0x80..0x8F の別パターンになる。
fn e2e_e48_bytes16(start : Int32) -> Array[Int32] {
  let out : Array[Int32] = []
  for i = 0; i < 16; i = i + 1 {
    out.push((start + i) & 0xFF)
  }
  out
}

///|
/// E48 の主データ（offset 0 に 64 バイト）。先頭 16B は連番 00..0F、
/// [16..31] は v128 の LE 解釈を見分ける非対称パターン
/// `F0 E1 D2 C3 B4 A5 96 87 78 69 5A 4B 3C 2D 1E 0F`、
/// [32..63] は store の非上書き検査用センチネル 0x5A。
fn e2e_e48_data() -> Array[Int32] {
  let d = e2e_e48_bytes16(0x00)
  d.append([
    0xF0, 0xE1, 0xD2, 0xC3, 0xB4, 0xA5, 0x96, 0x87, 0x78, 0x69, 0x5A, 0x4B, 0x3C,
    0x2D, 0x1E, 0x0F,
  ])
  while d.length() < 64 {
    d.push(0x5A)
  }
  d
}

///|
/// E48 の最終有効位置データ（65520..65535 に 0x80..0x8F）。lane 3 は
/// 0x8F8E8D8C になる（16B の最終位置を 1 バイトも取りこぼさない検査）。
fn e2e_e48_last_data() -> Array[Int32] {
  e2e_e48_bytes16(0x80)
}

///|
/// E48 部分 store 不変のデータ（65520..65535）。OOB な v128.store(65521) は
/// 1 バイトも書かず、Node の trap 後メモリ読みでこの 16 バイトが不変であることを
/// 確認する。
fn e2e_e48_partial_data() -> Array[Int32] {
  [
    0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77,
    0x88, 0x99, 0x00,
  ]
}

///|
/// E48: `i32.const addr; 0xFD 0x00; align; offset`（v128.load）。
fn e2e_e48_load(
  b : Array[Int32],
  addr : Int32,
  align : Int32,
  offset : Int32,
) -> Unit {
  e2e_i32_const(b, addr)
  b.append([0xFD, 0x00])
  b.push(align)
  b.append(e2e_uleb(offset))
}

///|
/// E48: `v128.store` の memarg だけを積む（addr と value は呼び出し側が先に積む）。
fn e2e_e48_store(b : Array[Int32], align : Int32, offset : Int32) -> Unit {
  b.append([0xFD, 0x0B])
  b.push(align)
  b.append(e2e_uleb(offset))
}

///|
/// E48: v128 から i32x4 lane を取り出す（0xFD 0x1B lane）。
fn e2e_e48_extract(b : Array[Int32], lane : Int32) -> Unit {
  b.append([0xFD, 0x1B, lane])
}

///|
/// E48: load した v128 の lane（i32）を i64 チェックサムへ畳む
/// （`i64.extend_i32_u` → acc + value*1000003。E44-E47 と同じ mix）。
fn e2e_e48_acc(
  b : Array[Int32],
  load_bytes : Array[Int32],
  lane : Int32,
) -> Unit {
  b.append(load_bytes)
  e2e_e48_extract(b, lane)
  b.push(0xAD) // i64.extend_i32_u
  e2e_e44_mix(b)
}

///|
/// E48 の load ケース body: 16B 幅の load を
/// - 自然アライン addr=0 offset=0（lane 0 = 0x03020100）
/// - 非アライン offset=7（lane 1 = 0x0E0D0C0B）
/// - 非アライン addr=3 align=0（lane 3 = 0xD2E1F00F）
/// - align=2 offset=4（lane 2 = 0x0F0E0D0C）
/// で読み、i64 チェックサムへ畳む（LE と lane 選択の両方を固定する）。
fn e2e_e48_load_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  let aligned : Array[Int32] = []
  e2e_e48_load(aligned, 0, 4, 0)
  e2e_e48_acc(b, aligned, 0)
  let unaligned_offset : Array[Int32] = []
  e2e_e48_load(unaligned_offset, 0, 0, 7)
  e2e_e48_acc(b, unaligned_offset, 1)
  let unaligned_addr : Array[Int32] = []
  e2e_e48_load(unaligned_addr, 3, 0, 0)
  e2e_e48_acc(b, unaligned_addr, 3)
  let small_align : Array[Int32] = []
  e2e_e48_load(small_align, 0, 2, 4)
  e2e_e48_acc(b, small_align, 2)
  b
}

///|
/// E48 の store ケース body: v128.const(P1) を addr=32 に store して
/// 直後に 4 lane を読み戻し、別パターン P2 を非アライン addr=33 に store して
/// lane 0/3 を読み戻す。さらに i32.load(32) と i32.load(49) で
/// 「store が 16B の外（32 と 49）を壊さない」ことを 0x5A センチネルで確認する。
/// P2 の store は 33..48 を書き、byte 32 と 49..52 は 0x5A のまま。
fn e2e_e48_store_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  e2e_i32_const(b, 32)
  e2e_e43_const(b, e2e_e48_bytes16(0x10)) // P1
  e2e_e48_store(b, 4, 0)
  for lane = 0; lane < 4; lane = lane + 1 {
    let ld : Array[Int32] = []
    e2e_e48_load(ld, 32, 4, 0)
    e2e_e48_acc(b, ld, lane)
  }
  e2e_i32_const(b, 33)
  e2e_e43_const(b, e2e_e48_bytes16(0x20)) // P2
  e2e_e48_store(b, 0, 0)
  let ld0 : Array[Int32] = []
  e2e_e48_load(ld0, 33, 0, 0)
  e2e_e48_acc(b, ld0, 0)
  let ld3 : Array[Int32] = []
  e2e_e48_load(ld3, 33, 0, 0)
  e2e_e48_acc(b, ld3, 3)
  // 非上書きの確認（byte 32 は P1 store の先頭 0x5A、byte 49 は store の外）。
  e2e_mem_load(b, 0x28, 32, 0, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x28, 49, 0, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  b
}

///|
/// E48: 最終有効位置（65520 = byte_len - 16）の v128.load は成功し、
/// lane 3 = 0x8F8E8D8C を返す。
fn e2e_e48_last_valid_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_e48_load(b, 65520, 4, 0)
  e2e_e48_extract(b, 3)
  b
}

///|
/// E48: 1 バイト超過（65521 + 16 > 65536）の v128.load は OOB trap。
fn e2e_e48_oob_load_body(addr : Int32) -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_e48_load(b, addr, 4, 0)
  e2e_e48_extract(b, 0)
  b
}

///|
/// E48: OOB な v128.store（addr 65521）の body。store は 16B のどこか 1 バイトでも
/// はみ出したら 1 バイトも書かない（Node の trap 後メモリで検査）。
fn e2e_e48_oob_store_body(addr : Int32) -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, addr)
  e2e_e43_const(b, e2e_e48_bytes16(0x40))
  e2e_e48_store(b, 4, 0)
  e2e_i32_const(b, 0)
  b
}

///|
/// E48: offset=0x80000000（u32 の上位ビット）。`mem_addr` の u64 計算で
/// 0x7FFFFFF0 を超えるため、境界検査より前の実効アドレス計算で trap する。
fn e2e_e48_oob_huge_offset_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 0)
  b.append([0xFD, 0x00, 0x04])
  b.append([0x80, 0x80, 0x80, 0x80, 0x08]) // offset = 0x80000000
  e2e_e48_extract(b, 0)
  b
}

///|
/// E48: 未使用 v128.load の trap 保持（OOB でも drop で削除されない）。
fn e2e_e48_oob_load_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_e48_load(b, 65521, 4, 0)
  b.push(0x1A) // drop
  e2e_i32_const(b, 0)
  b
}

///|
/// E48: 未使用 v128.store の trap 保持（結果を持たない store も削除されない）。
fn e2e_e48_oob_store_unused_body() -> Array[Int32] {
  e2e_e48_oob_store_body(65521)
}

///|
/// E48: store の評価順 addr → val。addr = 1 / 0（divide_by_zero）を先に評価し、
/// val 側の OOB v128.load（addr 65536）より先に trap することを確認する。
/// lower が val を先に評価すると out_of_bounds になり、このケースで検出する。
fn e2e_e48_order_addr_before_val_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 1)
  e2e_i32_const(b, 0)
  b.push(0x6D) // i32.div_s（addr）
  e2e_e48_load(b, 65536, 4, 0) // val（OOB v128.load）
  e2e_e48_store(b, 4, 0)
  e2e_i32_const(b, 0)
  b
}

///|
/// E48: load → store → load の順序。v128.load(0) を 64 に store してから
/// v128.load(64) の 4 lane を読む。store が load より前に移動すると 0 が読める。
fn e2e_e48_load_store_order_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  e2e_i32_const(b, 64)
  let src : Array[Int32] = []
  e2e_e48_load(src, 0, 4, 0)
  b.append(src)
  e2e_e48_store(b, 4, 0)
  for lane = 0; lane < 4; lane = lane + 1 {
    let ld : Array[Int32] = []
    e2e_e48_load(ld, 64, 4, 0)
    e2e_e48_acc(b, ld, lane)
  }
  b
}

///|
/// E48: store の offset（addr=0, offset=16 → 実効 16..31）。v128.const を
/// align=2 で store し、同じ offset の v128.load で 4 lane を読み戻す。
/// 実効アドレスより前（byte 15 = 0x0F）と後（byte 32 = 0x5A）が変わらないことを
/// i32.load で確認する。
fn e2e_e48_store_offset_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  e2e_i32_const(b, 0)
  e2e_e43_const(b, e2e_e48_bytes16(0x60))
  e2e_e48_store(b, 2, 16)
  for lane = 0; lane < 4; lane = lane + 1 {
    let ld : Array[Int32] = []
    e2e_e48_load(ld, 0, 2, 16)
    e2e_e48_acc(b, ld, lane)
  }
  // 実効アドレスの外（15 と 32）は data のまま。
  e2e_mem_load(b, 0x28, 15, 0, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  e2e_mem_load(b, 0x28, 32, 0, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  b
}

// ---------------------------------------------------------------------------
// SIMD S3b: 拡張 load 6 + splat 4 + zero 2 + lane load/store 8（E49）。
// ---------------------------------------------------------------------------

///|
/// E49 の主データ（offset 0 に 96 バイト）。
/// [0..7]   = 80 FF 7F 00 81 FE 01 02（load8x8/load16x4 の符号・ゼロ拡張境界）
/// [8..15]  = 10 20 30 40 50 60 70 80（splat/拡張の非アライン・offset 用）
/// [16..23] = EF CD AB 89 67 45 23 01（load32x2 と splat32/64 の符号境界）
/// [24..31] = FF FF FF FF 00 00 00 80（zero/64 系の下位・上位境界）
/// [32..95] = 0x5A（lane store の非上書き検査用センチネル）
fn e2e_e49_data() -> Array[Int32] {
  let d : Array[Int32] = [
    0x80, 0xFF, 0x7F, 0x00, 0x81, 0xFE, 0x01, 0x02, 0x10, 0x20, 0x30, 0x40, 0x50,
    0x60, 0x70, 0x80, 0xEF, 0xCD, 0xAB, 0x89, 0x67, 0x45, 0x23, 0x01, 0xFF, 0xFF,
    0xFF, 0xFF, 0x00, 0x00, 0x00, 0x80,
  ]
  while d.length() < 96 {
    d.push(0x5A)
  }
  d
}

///|
/// E49 のレーン検査用ベクタ V（0x10..0x1F の連番 16 バイト）。
/// i8x16 lane15 = 0x1F、i16x8 lane7 = 0x1F1E、i32x4 lane3 = 0x1F1E1D1C、
/// i64x2 lane1 = 0x1F1E1D1C1B1A1918。
fn e2e_e49_vec() -> Array[Int32] {
  e2e_e48_bytes16(0x10)
}

///|
/// E49 の幅 1/2/4/8 の最終有効位置用データ（65528..65535）。
/// 65528..65535 = F0 DE BC 9A 78 56 34 92（u64 = 0x923456789ABCDEF0）、
/// 65532..65535 = 78 56 34 92（u32 = 0x92345678）、
/// 65534..65535 = 34 92（u16 = 0x9234）、65535 = 0x92。
fn e2e_e49_end8_data() -> Array[Int32] {
  [0xF0, 0xDE, 0xBC, 0x9A, 0x78, 0x56, 0x34, 0x92]
}

///|
/// E49 の最終有効位置（lane）用データ（65520..65535 に 0x80..0x8F）。
fn e2e_e49_last_data() -> Array[Int32] {
  e2e_e48_bytes16(0x80)
}

///|
/// E49: `i32.const addr; 0xFD <sub> align offset` の列を返す
/// （拡張 load / splat / zero / v128.load 用）。
fn e2e_e49_load_seq(
  sub : Int32,
  addr : Int32,
  align : Int32,
  offset : Int32,
) -> Array[Int32] {
  let s : Array[Int32] = []
  e2e_i32_const(s, addr)
  s.append([0xFD])
  s.append(e2e_uleb(sub))
  s.push(align)
  s.append(e2e_uleb(offset))
  s
}

///|
/// E49: `i32.const addr; v128.const V; 0xFD <sub> align offset; lane` の列を
/// 返す（lane load / lane store 用。Wasm のオペランド順 addr → vec、即値は
/// memarg の後ろの lane）。
fn e2e_e49_lane_seq(
  sub : Int32,
  addr : Int32,
  align : Int32,
  offset : Int32,
  lane : Int32,
  vec : Array[Int32],
) -> Array[Int32] {
  let s : Array[Int32] = []
  e2e_i32_const(s, addr)
  e2e_e43_const(s, vec)
  s.append([0xFD])
  s.append(e2e_uleb(sub))
  s.push(align)
  s.append(e2e_uleb(offset))
  s.push(lane)
  s
}

///|
/// E49: スタック上の v128 から `kind` 幅（8/16/32/64）の lane を 1 個取り出し、
/// i64 チェックサムへ畳む（8/16/32 は i64.extend_i32_u でゼロ拡張、64 はそのまま）。
/// extract はすべて zero 拡張版（`_u` / i32x4 / i64x2）を使い、lane の生ビットを
/// 観測する。
fn e2e_e49_acc_lane(b : Array[Int32], kind : Int32, lane : Int32) -> Unit {
  if kind == 8 {
    b.append([0xFD, 0x16, lane]) // i8x16.extract_lane_u
    b.push(0xAD) // i64.extend_i32_u
  } else if kind == 16 {
    b.append([0xFD, 0x19, lane]) // i16x8.extract_lane_u
    b.push(0xAD)
  } else if kind == 32 {
    b.append([0xFD, 0x1B, lane]) // i32x4.extract_lane
    b.push(0xAD)
  } else {
    b.append([0xFD, 0x1D, lane]) // i64x2.extract_lane
  }
  e2e_e44_mix(b)
}

///|
/// E49: `load_bytes` が積む v128 の全 lane を (再ロード + 抽出 + 畳み込み) で
/// 検査する。`kind` は lane 幅、`nlanes` は lane 数。再ロードは各 lane で
/// 同じ命令を繰り返す（E48 の load ケースと同じ検査方式）。
fn e2e_e49_acc_all(
  b : Array[Int32],
  load_bytes : Array[Int32],
  kind : Int32,
  nlanes : Int32,
) -> Unit {
  for lane = 0; lane < nlanes; lane = lane + 1 {
    b.append(load_bytes)
    e2e_e49_acc_lane(b, kind, lane)
  }
}

///|
/// E49: スタック上の v128 から i32x4 lane を 1 個取り出し、i64 チェックサムへ
/// 畳む。
fn e2e_e49_acc_i32x4_lane(b : Array[Int32], lane : Int32) -> Unit {
  b.append([0xFD, 0x1B, lane]) // i32x4.extract_lane
  b.push(0xAD) // i64.extend_i32_u
  e2e_e44_mix(b)
}

///|
/// E49: 拡張 load 6 命令（load8x8_s/u, load16x4_s/u, load32x2_s/u）。
/// すべて 8B 読みで、8/16/32 ビットの符号拡張・ゼロ拡張を lane 値で区別する。
/// 非アライン（addr=1 / offset=3）と offset=15（addr=1 → 実効 16）を含む。
fn e2e_e49_extend_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  // load8x8_s addr=0 align=3 offset=0（i16x8 lane 8 個）
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x01, 0, 3, 0), 16, 8)
  // load8x8_u offset=3 align=0（非アライン、bytes 3..10）
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x02, 0, 0, 3), 16, 8)
  // load16x4_s addr=0 align=3 offset=0（i32x4 lane 4 個）
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x03, 0, 3, 0), 32, 4)
  // load16x4_u addr=1 align=0 offset=0（非アライン）
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x04, 1, 0, 0), 32, 4)
  // load32x2_s addr=16 align=3 offset=0（i64x2 lane 2 個）
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x05, 16, 3, 0), 64, 2)
  // load32x2_u addr=1 align=0 offset=15（実効 16）
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x06, 1, 0, 15), 64, 2)
  b
}

///|
/// E49: splat 4 命令（load8/16/32/64_splat）。読み込んだスカラーが全 lane に
/// 複製されることを全 lane 抽出で確認する。16 と 32 は非アライン。
fn e2e_e49_splat_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  // load8_splat: addr=0 offset=1 → data[1]=0xFF を 16 lane に複製
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x07, 0, 0, 1), 8, 16)
  // load16_splat: addr=9 → data[9..10]=20 30 → 0x3020 を 8 lane に複製
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x08, 9, 0, 0), 16, 8)
  // load32_splat: addr=16 → 0x89ABCDEF を 4 lane に複製
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x09, 16, 2, 0), 32, 4)
  // load64_splat: addr=24 → 0x80000000FFFFFFFF を 2 lane に複製
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x0A, 24, 3, 0), 64, 2)
  b
}

///|
/// E49: zero 2 命令（load32_zero / load64_zero）。下位 lane に読み込んだ値が
/// 入り、上位 lane がゼロになることを全 lane 抽出で確認する。offset と
/// 非アラインの実効アドレスも含む。
fn e2e_e49_zero_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  // load32_zero: addr=16 → lane0 0x89ABCDEF、lane1..3 は 0
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x5C, 16, 2, 0), 32, 4)
  // load32_zero: addr=0 offset=17（非アライン、bytes 17..20 = CD AB 89 67）
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x5C, 0, 0, 17), 32, 4)
  // load64_zero: addr=24 → lane0 0x80000000FFFFFFFF、lane1 は 0
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x5D, 24, 3, 0), 64, 2)
  // load64_zero: addr=1 offset=23（実効 24）
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x5D, 1, 0, 23), 64, 2)
  b
}

///|
/// E49: lane load 4 命令（load8/16/32/64_lane）。指定 lane だけが読み込んだ
/// 値に変わり、他の lane は入力ベクタ V のままであることを全 lane 抽出で
/// 確認する。各幅で lane 0 と最大 lane（15/7/3/1）の境界を検査し、16/32/64 は
/// 非アラインのアドレスも含む。
fn e2e_e49_lane_load_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let v = e2e_e49_vec()
  e2e_i64_const(b, 0L)
  // load8_lane: lane0@addr=1(0xFF)、lane15@addr=24(0xFF)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x54, 1, 0, 0, 0, v), 8, 16)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x54, 24, 0, 0, 15, v), 8, 16)
  // load16_lane: lane0@addr=8(0x2010)、lane7@addr=11(非アライン 0x5040)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x55, 8, 1, 0, 0, v), 16, 8)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x55, 11, 0, 0, 7, v), 16, 8)
  // load32_lane: lane0@addr=16(0x89ABCDEF)、lane3@addr=17(非アライン 0x6789ABCD)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x56, 16, 2, 0, 0, v), 32, 4)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x56, 17, 0, 0, 3, v), 32, 4)
  // load64_lane: lane0@addr=24(0x80000000FFFFFFFF)、
  //              lane1@addr=17(非アライン 0xFF0123456789ABCD)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x57, 24, 3, 0, 0, v), 64, 2)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x57, 17, 0, 0, 1, v), 64, 2)
  b
}

///|
/// E49: lane store 4 命令（store8/16/32/64_lane）。各幅で lane 0 と最大 lane を
/// センチネル領域（[32..95] = 0x5A）へ書き込み、直後に v128.load で全 lane を
/// 読み戻して、指定 lane の幅だけが書き換わり他のバイトが 0x5A のままであること、
/// および入力ベクタ V が壊れないことを確認する。
fn e2e_e49_lane_store_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let v = e2e_e49_vec()
  e2e_i64_const(b, 0L)
  // 8 lane store: lane0→32 (0x10)、lane15→34 (0x1F)
  b.append(e2e_e49_lane_seq(0x58, 32, 0, 0, 0, v))
  b.append(e2e_e49_lane_seq(0x58, 34, 0, 0, 15, v))
  // 16 lane store: lane0→35 (非アライン 0x1110)、lane7→38 (0x1F1E)
  b.append(e2e_e49_lane_seq(0x59, 35, 0, 0, 0, v))
  b.append(e2e_e49_lane_seq(0x59, 38, 1, 0, 7, v))
  // 32 lane store: lane0→41 (非アライン 0x13121110)、lane3→46 (0x1F1E1D1C)
  b.append(e2e_e49_lane_seq(0x5A, 41, 0, 0, 0, v))
  b.append(e2e_e49_lane_seq(0x5A, 46, 2, 0, 3, v))
  // 64 lane store: lane0→51 (非アライン 0x1716151413121110)、
  //                lane1→60 (0x1F1E1D1C1B1A1918)
  b.append(e2e_e49_lane_seq(0x5B, 51, 0, 0, 0, v))
  b.append(e2e_e49_lane_seq(0x5B, 60, 3, 0, 1, v))
  // 書き込み後のメモリ [16..79] を v128.load 4 回で全 lane 検査する
  // （前後 [16..31] と [68..79] の不変も含む）。
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x00, 16, 0, 0), 32, 4)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x00, 32, 0, 0), 32, 4)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x00, 48, 0, 0), 32, 4)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x00, 64, 0, 0), 32, 4)
  // 入力ベクタ V が store で壊れていないことを再確認する。
  e2e_e43_const(b, v)
  e2e_e49_acc_i32x4_lane(b, 0)
  e2e_e43_const(b, v)
  e2e_e49_acc_i32x4_lane(b, 1)
  e2e_e43_const(b, v)
  e2e_e49_acc_i32x4_lane(b, 2)
  e2e_e43_const(b, v)
  e2e_e49_acc_i32x4_lane(b, 3)
  b
}

///|
/// E49: 1B 幅（load8_splat）の最終有効位置 65535（data[65535] = 0x92）。
fn e2e_e49_last_valid_1_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x07, 65535, 0, 0), 8, 16)
  b
}

///|
/// E49: 1B 幅の 1 バイト超過（65536）の load8_splat は OOB trap。
fn e2e_e49_oob_load_splat_body(
  sub : Int32,
  addr : Int32,
  align : Int32,
) -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, addr)
  b.append([0xFD])
  b.append(e2e_uleb(sub))
  b.push(align)
  b.push(0) // offset=0
  b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0
  b
}

///|
/// E49: 2B 幅（load16_splat）の最終有効位置 65534（data[65534..65535] = 0x9234）。
fn e2e_e49_last_valid_2_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x08, 65534, 1, 0), 16, 8)
  b
}

///|
/// E49: 4B 幅（load32_zero と load32_splat）の最終有効位置 65532
/// （data[65532..65535] = 0x92345678）。
fn e2e_e49_last_valid_4_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x5C, 65532, 2, 0), 32, 4)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x09, 65532, 2, 0), 32, 4)
  b
}

///|
/// E49: 8B 幅の最終有効位置 65528（data[65528..65535] = 0x923456789ABCDEF0）。
/// 拡張 load 6 命令 + load64_splat + load64_zero のすべてが成功する。
fn e2e_e49_last_valid_8_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x01, 65528, 3, 0), 16, 8)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x02, 65528, 3, 0), 16, 8)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x03, 65528, 3, 0), 32, 4)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x04, 65528, 3, 0), 32, 4)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x05, 65528, 3, 0), 64, 2)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x06, 65528, 3, 0), 64, 2)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x0A, 65528, 3, 0), 64, 2)
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x5D, 65528, 3, 0), 64, 2)
  b
}

///|
/// E49: lane 命令の最終有効位置。まず各幅の lane load（最大 lane）を最終有効
/// 位置（8→65535、16→65534、32→65532、64→65528）で行い、次に各幅の lane store
/// （最大 lane）を同じ位置へ行って直後に v128.load(65520) で全 lane を検査する。
fn e2e_e49_last_valid_lane_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let v = e2e_e49_vec()
  e2e_i64_const(b, 0L)
  // 最終有効位置の lane load（最大 lane に読み込み、他 lane は V のまま）。
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x54, 65535, 0, 0, 15, v), 8, 16)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x55, 65534, 1, 0, 7, v), 16, 8)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x56, 65532, 2, 0, 3, v), 32, 4)
  e2e_e49_acc_all(b, e2e_e49_lane_seq(0x57, 65528, 3, 0, 1, v), 64, 2)
  // 最終有効位置の lane store（最大 lane）→ v128.load(65520) の 4 lane を検査。
  b.append(e2e_e49_lane_seq(0x58, 65535, 0, 0, 15, v))
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x00, 65520, 4, 0), 32, 4)
  b.append(e2e_e49_lane_seq(0x59, 65534, 1, 0, 7, v))
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x00, 65520, 4, 0), 32, 4)
  b.append(e2e_e49_lane_seq(0x5A, 65532, 2, 0, 3, v))
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x00, 65520, 4, 0), 32, 4)
  b.append(e2e_e49_lane_seq(0x5B, 65528, 3, 0, 1, v))
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x00, 65520, 4, 0), 32, 4)
  b
}

///|
/// E49: lane load の 1 バイト超過 OOB。addr は幅ごとの最終有効位置 + 1、
/// 結果を i32x4.extract_lane 0 で使用する（未使用最適化の影響を受けない）。
fn e2e_e49_oob_lane_load_body(
  sub : Int32,
  addr : Int32,
  align : Int32,
) -> Array[Int32] {
  let b : Array[Int32] = []
  let v = e2e_e49_vec()
  e2e_i32_const(b, addr)
  e2e_e43_const(b, v)
  b.append([0xFD])
  b.append(e2e_uleb(sub))
  b.push(align)
  b.push(0) // offset=0
  b.push(0) // lane=0
  b.append([0xFD, 0x1B, 0x00])
  b
}

///|
/// E49: lane store の 1 バイト超過 OOB。addr は幅ごとの最終有効位置 + 1。
fn e2e_e49_oob_lane_store_body(
  sub : Int32,
  addr : Int32,
  align : Int32,
  lane : Int32,
) -> Array[Int32] {
  let b : Array[Int32] = []
  let v = e2e_e49_vec()
  e2e_i32_const(b, addr)
  e2e_e43_const(b, v)
  b.append([0xFD])
  b.append(e2e_uleb(sub))
  b.push(align)
  b.push(0) // offset=0
  b.push(lane)
  e2e_i32_const(b, 0)
  b
}

///|
/// E49: 未使用 lane store の trap 保持。`store8_lane` を addr=0,
/// offset=0x80000000（u32 上位ビット）で行い、結果を使わずに i32.const 0 を
/// 返す。実効アドレス計算の OOB で trap する。
fn e2e_e49_oob_lane_store_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 0)
  e2e_e43_const(b, e2e_e49_vec())
  b.append([0xFD, 0x58, 0x00]) // store8_lane, align=0
  b.append([0x80, 0x80, 0x80, 0x80, 0x08]) // offset=0x80000000
  b.push(0x00) // lane=0
  e2e_i32_const(b, 0)
  b
}

///|
/// E49: 未使用の OOB 拡張 load の trap 保持（drop しても削除されない）。
fn e2e_e49_oob_extend_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 65529)
  b.append([0xFD, 0x01, 0x03, 0x00]) // load8x8_s align=3 offset=0
  b.push(0x1A) // drop
  e2e_i32_const(b, 0)
  b
}

///|
/// E49: offset=0x80000000（u32 上位ビット）の load16x4_u。実効アドレス計算で
/// 0x7FFFFFF0 を超えるため OOB trap。
fn e2e_e49_oob_offset_huge_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 0)
  b.append([0xFD, 0x04, 0x00]) // load16x4_u, align=0
  b.append([0x80, 0x80, 0x80, 0x80, 0x08]) // offset=0x80000000
  b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0
  b
}

///|
/// E49: lane store の評価順 addr → vec。addr は 1/0（divide_by_zero）、
/// vec は OOB の load8x8_s（65536）。addr が先に評価されれば divide_by_zero で
/// trap し、vec が先なら out_of_bounds になる。
fn e2e_e49_order_addr_before_vec_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 1)
  e2e_i32_const(b, 0)
  b.push(0x6D) // i32.div_s（addr）
  e2e_i32_const(b, 65536)
  b.append([0xFD, 0x01, 0x03, 0x00]) // load8x8_s（vec、OOB）
  b.append([0xFD, 0x58, 0x00, 0x00, 0x00]) // store8_lane align=0 offset=0 lane=0
  e2e_i32_const(b, 0)
  b
}

///|
/// E49: lane load の評価順 addr → vec。addr は 1/0、vec は OOB の
/// load8_splat（65536）。addr が先なら divide_by_zero で trap する。
fn e2e_e49_order_lane_load_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 1)
  e2e_i32_const(b, 0)
  b.push(0x6D) // i32.div_s（addr）
  e2e_i32_const(b, 65536)
  b.append([0xFD, 0x07, 0x00, 0x00]) // load8_splat（vec、OOB）
  b.append([0xFD, 0x54, 0x00, 0x00, 0x00]) // load8_lane align=0 offset=0 lane=0
  b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0
  b
}

///|
/// E49: lane store → load の順序。store8_lane → i32.load(0)、
/// store32_lane → i32.load(0)、store64_lane → v128.load(0) と i32.load(8) で
/// 直前の lane store が後続の load に見えること、幅外のバイトが変わらないことを
/// 確認する。
fn e2e_e49_lane_store_order_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let v = e2e_e49_vec()
  e2e_i64_const(b, 0L)
  // store8_lane lane0(0x10) → addr 0。i32.load(0) は bytes [10 FF 7F 00]。
  b.append(e2e_e49_lane_seq(0x58, 0, 0, 0, 0, v))
  e2e_mem_load(b, 0x28, 0, 2, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  // store32_lane lane1(0x17161514) → addr 0。i32.load(0) = 0x17161514。
  b.append(e2e_e49_lane_seq(0x5A, 0, 0, 0, 1, v))
  e2e_mem_load(b, 0x28, 0, 2, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  // store64_lane lane0(0x1716151413121110) → addr 0。v128.load(0) の 4 lane と
  // i32.load(8)（bytes 8..11 = 0x40302010 のまま）を検査。
  b.append(e2e_e49_lane_seq(0x5B, 0, 0, 0, 0, v))
  e2e_e49_acc_all(b, e2e_e49_load_seq(0x00, 0, 4, 0), 32, 4)
  e2e_mem_load(b, 0x28, 8, 2, 0)
  b.push(0xAD)
  e2e_e44_mix(b)
  b
}

///|
/// E49: OOB な store64_lane（addr=65529, width=8 → 65529+8 > 65536）の body。
/// 1 バイトも書かずに trap することを Node の trap 後メモリで検査する。
fn e2e_e49_oob_store64_lane_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.append(e2e_e49_lane_seq(0x5B, 65529, 3, 0, 1, e2e_e49_vec()))
  e2e_i32_const(b, 0)
  b
}

// ---------------------------------------------------------------------------
// SIMD S4a: v128 論理・bitselect・shuffle/swizzle（E51）。
//
// 7 命令（v128.not / v128.and / v128.andnot / v128.or / v128.bitselect /
// i8x16.shuffle / i8x16.swizzle）を data 無しの 1 関数で実行し、結果を
// extract_lane で取り出して i64 チェックサムへ畳む。チェックサムは lane ごとに
// 異なる重み 131^(lane+1)（mod 2^64）を掛けて加算するため順序依存になり、
// shuffle の lane 選択や swizzle の index 対応の入れ替えも検出できる。
// ---------------------------------------------------------------------------

///|
/// E51 の既知パターン A（16B）: 8 ビット境界（0x00/0x01/0x7F/0x80/0xFF）と
/// 0x55/0xAA/0x33/0xCC/0x0F/0xF0 を含む。
fn e2e_e51_a() -> Array[Int32] {
  [
    0x00, 0x01, 0x7F, 0x80, 0xFF, 0x55, 0xAA, 0x0F, 0xF0, 0x33, 0xCC, 0x12, 0x34,
    0x56, 0x78, 0x9A,
  ]
}

///|
/// E51 の既知パターン B（16B）。A とは全バイトで異なり、and/andnot/or の
/// 3 命令を区別できる（andnot の引数順を逆にすると結果が入れ替わる）。
fn e2e_e51_b() -> Array[Int32] {
  [
    0x0F, 0xF0, 0x33, 0xCC, 0x55, 0xAA, 0x01, 0x80, 0x7F, 0xFE, 0xFF, 0x00, 0x12,
    0x34, 0x56, 0x78,
  ]
}

///|
/// E51 の bitselect マスク C（16B）。0x00/0xFF（全 b / 全 a）と 0x01/0x80/
/// 0x7F/0xFE（1 ビット境界）を各バイトに並べ、`(a&c)|(b&~c)` を固定する。
fn e2e_e51_c() -> Array[Int32] {
  [
    0xFF, 0x00, 0x0F, 0xF0, 0x33, 0xCC, 0x55, 0xAA, 0x01, 0x80, 0x7F, 0xFE, 0x00,
    0xFF, 0x12, 0x34,
  ]
}

///|
/// E51 の shuffle / swizzle 入力 A: lane i = 0x10 + i（0x10..0x1F）。
fn e2e_e51_alpha() -> Array[Int32] {
  [
    0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1C,
    0x1D, 0x1E, 0x1F,
  ]
}

///|
/// E51 の shuffle 入力 B: lane i = 0xE0 + i（0xE0..0xEF）。A と値域が重なら
/// ないため、index < 16（A）と index >= 16（B）の選択を取り違えると必ず値が
/// 変わる。
fn e2e_e51_beta() -> Array[Int32] {
  [
    0xE0, 0xE1, 0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xEB, 0xEC,
    0xED, 0xEE, 0xEF,
  ]
}

///|
/// E51 の shuffle 16 lane 即値。境界 lane index 0（A[0]）/ 15（A[15]）/
/// 16（B[0]）/ 31（B[15]）を先頭 4 lane に置き、残りも A/B の両側から
/// 選んで全 16 lane 即値を固定する。
fn e2e_e51_shuffle_lanes() -> Array[Int32] {
  [0, 15, 16, 31, 1, 14, 17, 30, 2, 13, 18, 29, 3, 12, 19, 28]
}

///|
/// E51 の shuffle 境界即値 0/31 の交互列（31 は B[15]、0 は A[0]）。
fn e2e_e51_extreme_lanes() -> Array[Int32] {
  [31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0]
}

///|
/// E51 の swizzle index 0..15（恒等写像）。
fn e2e_e51_swizzle_idx() -> Array[Int32] {
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
}

///|
/// E51 の swizzle 範囲外 index 混在列。index 16/17/31/32/127/128/255/254 は
/// API 実測（`@simd.i8x16_swizzle` の実装）では 0 を返す。index 0 と 15 を
/// 同じ index ベクトルに混ぜ、in-range の選択と out-of-range の 0 を区別する。
fn e2e_e51_swizzle_oor() -> Array[Int32] {
  [16, 17, 31, 32, 127, 128, 255, 0, 15, 18, 33, 64, 65, 126, 129, 254]
}

///|
/// E51: `v128.const`（0xFD 0x0C + 16B LE）を積む。
fn e2e_e51_vconst(b : Array[Int32], bytes : Array[Int32]) -> Unit {
  b.append([0xFD, 0x0C])
  b.append(bytes)
}

///|
/// E51 の lane 重み 131^(lane+1)（Int64 の mod 2^64 折り返し）。
fn e2e_e51_weight(lane : Int32) -> Int64 {
  let mut w = 1L
  for i = 0; i <= lane; i = i + 1 {
    w = w * 131L
  }
  w
}

///|
/// E51 のチェックサム畳み込み: スタック `[acc(i64), v(i32)]` を
/// `acc + v * 131^(lane+1)` にする（v は `i64.extend_i32_s` で符号拡張）。
/// 重みが lane ごとに異なるため、和は lane の順序に依存する。
fn e2e_e51_acc(b : Array[Int32], lane : Int32) -> Unit {
  b.push(0xAC) // i64.extend_i32_s
  b.push(0x42) // i64.const weight
  b.append(e2e_sleb64(e2e_e51_weight(lane)))
  b.push(0x7E) // i64.mul
  b.push(0x7C) // i64.add
}

///|
/// E51: スタック上の v128 を local 0（v128）へ保存し、i32x4 lane 0..3 を
/// 重み付きで畳み込む（呼び出し側は local 0 を v128 で宣言する）。
fn e2e_e51_fold_i32x4(b : Array[Int32]) -> Unit {
  b.append([0x21, 0x00]) // local.set 0
  for lane = 0; lane < 4; lane = lane + 1 {
    b.append([0x20, 0x00]) // local.get 0
    b.append([0xFD, 0x1B, lane]) // i32x4.extract_lane lane
    e2e_e51_acc(b, lane)
  }
}

///|
/// E51: スタック上の v128 を local 0（v128）へ保存し、i8x16 lane 0..15 を
/// `i8x16.extract_lane_u` で 1 個ずつ取り出して重み付きで畳み込む。
fn e2e_e51_fold_i8x16(b : Array[Int32]) -> Unit {
  b.append([0x21, 0x00])
  for lane = 0; lane < 16; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x16, lane])
    e2e_e51_acc(b, lane)
  }
}

///|
/// E51-logic の body: v128.not(A) と A,B の and/andnot/or を実行し、各結果の
/// i32x4 lane 0..3 を重み付き i64 チェックサムへ畳む。
fn e2e_e51_logic_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00] // i64.const 0（acc）
  e2e_e51_vconst(b, e2e_e51_a())
  b.append([0xFD, 0x4D]) // v128.not
  e2e_e51_fold_i32x4(b)
  for sub in [0x4E, 0x4F, 0x50] {
    e2e_e51_vconst(b, e2e_e51_a())
    e2e_e51_vconst(b, e2e_e51_b())
    b.append([0xFD, sub]) // v128.and / v128.andnot / v128.or
    e2e_e51_fold_i32x4(b)
  }
  b
}

///|
/// E51-bitselect の body: bitselect(A, B, C) = (A&C)|(B&~C) を実行し、
/// i32x4 lane 0..3 を重み付き i64 チェックサムへ畳む。
fn e2e_e51_bitselect_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  e2e_e51_vconst(b, e2e_e51_a())
  e2e_e51_vconst(b, e2e_e51_b())
  e2e_e51_vconst(b, e2e_e51_c())
  b.append([0xFD, 0x52]) // v128.bitselect
  e2e_e51_fold_i32x4(b)
  b
}

///|
/// E51-shuffle の body: 16 lane 即値 [0, 15, 16, 31, ...] で A/B の境界 lane
/// を選んで全 16 出力バイトを畳み、続けて境界即値 0/31 の交互列の出力
/// lane 0..3 を畳む。
fn e2e_e51_shuffle_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  e2e_e51_vconst(b, e2e_e51_alpha())
  e2e_e51_vconst(b, e2e_e51_beta())
  b.append([0xFD, 0x0D]) // i8x16.shuffle
  b.append(e2e_e51_shuffle_lanes())
  e2e_e51_fold_i8x16(b)
  e2e_e51_vconst(b, e2e_e51_alpha())
  e2e_e51_vconst(b, e2e_e51_beta())
  b.append([0xFD, 0x0D])
  b.append(e2e_e51_extreme_lanes())
  b.append([0x21, 0x00]) // local.set 0
  for lane = 0; lane < 4; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x16, lane])
    e2e_e51_acc(b, lane)
  }
  b
}

///|
/// E51-swizzle の body: index 0..15（恒等）と範囲外 index 混在列
/// （16/17/31/32/127/128/255/254 は 0、0 と 15 は in-range）の 2 回の
/// swizzle の全 16 バイト出力をそれぞれ重み付き i64 チェックサムへ畳む。
fn e2e_e51_swizzle_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  e2e_e51_vconst(b, e2e_e51_alpha())
  e2e_e51_vconst(b, e2e_e51_swizzle_idx())
  b.append([0xFD, 0x0E]) // i8x16.swizzle
  e2e_e51_fold_i8x16(b)
  e2e_e51_vconst(b, e2e_e51_alpha())
  e2e_e51_vconst(b, e2e_e51_swizzle_oor())
  b.append([0xFD, 0x0E])
  e2e_e51_fold_i8x16(b)
  b
}

// SIMD S4b: i8x16 整数演算 17 命令（E52）。
//
// abs/neg/popcnt・add/sub と飽和・min/max・avgr_u・shift 3 を data 不要の
// 1 関数で実行し、結果を i8x16.extract_lane_u で取り出して E51 と共通の
// 順序依存 i64 チェックサム（重み 131^(lane+1)）へ畳む。shift は
// count 0/1/7/8/9/15/255 を同じベクタに適用し、仕様の `count & 7` マスクと
// 符号（shr_s）/ゼロ（shr_u）拡張を engine オラクルと比較する。
// ---------------------------------------------------------------------------

///|
/// E52 の abs/neg 入力（16B）。-128 (0x80) の abs/neg が 0x80 に wrap する
/// こと、0x7F/0xFF/0x00/0x01/0x81 などの 8 ビット境界を含む。
fn e2e_e52_unary_vec() -> Array[Int32] {
  [
    0x80, 0x7F, 0xFF, 0x00, 0x01, 0x81, 0x7E, 0x02, 0xFE, 0x0F, 0x55, 0xAA, 0x33,
    0xCC, 0x64, 0xC8,
  ]
}

///|
/// E52 の popcnt 入力（16B）。0x00/0xFF（0/8 ビット）、0x0F（4）、
/// 0x01/0x80/0x02/0x04/0x08/0x10/0x20/0x40（1）、0x7F（7）、
/// 0xAA/0x55/0x33/0xCC（4）を含む。
fn e2e_e52_popcnt_vec() -> Array[Int32] {
  [
    0x00, 0xFF, 0x0F, 0x01, 0x80, 0x7F, 0xAA, 0x55, 0x33, 0xCC, 0x02, 0x04, 0x08,
    0x10, 0x20, 0x40,
  ]
}

///|
/// E52 の add/sub 入力 A（16B）。B と組で各 lane に wrap・飽和の境界を割り当てる:
/// 0xFF+0x01 / 0x80+0x80 / 100+100 / 127+1 / 200+100 / 0x7F-(-1) /
/// 0x80-1 / 0-1 / 5-10 / 10-5 / -128+(-1) を含む。
fn e2e_e52_bin_a() -> Array[Int32] {
  [
    0xFF, 0x80, 0x7F, 0x01, 0x00, 0x05, 0x64, 0x7F, 0x80, 0xC8, 0x01, 0x0A, 0x80,
    0x00, 0x80, 0x7F,
  ]
}

///|
/// E52 の add/sub 入力 B（16B）。A と組で飽和境界（127+1=127、100+100=127、
/// -128+(-1)=-128、255+1=255、200+100=255、-128-1=-128、127-(-1)=127、
/// 0-1=0、5-10=0）を含む。
fn e2e_e52_bin_b() -> Array[Int32] {
  [
    0x01, 0x80, 0x01, 0xFF, 0x01, 0x0A, 0x64, 0xFF, 0x01, 0x64, 0xFF, 0x05, 0x80,
    0x00, 0xFF, 0xFF,
  ]
}

///|
/// E52 の min/max/avgr_u 入力 A（16B）。符号付き/符号なしの大小が逆転する組
/// （-128 vs 127、-1 vs 0、0xAA(-86) vs 0x55(85)）と、avgr_u の
/// 255+255 / 1+2 / 0+0 / 128+127 を含む。
fn e2e_e52_minmax_a() -> Array[Int32] {
  [
    0x80, 0x7F, 0xFF, 0x00, 0x01, 0x80, 0x7F, 0xFE, 0x01, 0xFF, 0x00, 0x80, 0x7F,
    0xAA, 0x55, 0x64,
  ]
}

///|
/// E52 の min/max/avgr_u 入力 B（16B）。A と組で signed と unsigned の min/max が
/// 食い違う lane（-128/127, -1/0, -2/-1, -86/85）、0xFF+0xFF（avgr_u=255）、
/// 1+2（=2）、0+0（=0）を含む。
fn e2e_e52_minmax_b() -> Array[Int32] {
  [
    0x7F, 0x80, 0x00, 0xFF, 0x02, 0x80, 0x7F, 0xFF, 0xFF, 0xFF, 0x00, 0x7F, 0x80,
    0x55, 0xAA, 0x64,
  ]
}

///|
/// E52 の shift 入力（16B）。符号ビット（0x80/0xFF/0x81/0xFE/0xAA/0xC0/0xF0/
/// 0xCC）と非符号バイト（0x7F/0x01/0x00/0x55/0x02/0x40/0x0F/0x33）を混在させ、
/// shr_s の符号拡張・shr_u のゼロ拡張・shl の桁落ちを区別する。
fn e2e_e52_shift_vec() -> Array[Int32] {
  [
    0x80, 0x7F, 0xFF, 0x01, 0x81, 0x00, 0xFE, 0x55, 0xAA, 0x02, 0x40, 0xC0, 0x0F,
    0xF0, 0x33, 0xCC,
  ]
}

///|
/// E52 の shift count。0/1/7（通常）と 8/9/15/255（仕様の `count & 7` で
/// 0/1/7/7 にマスクされる境界）を含む。
fn e2e_e52_shift_counts() -> Array[Int32] {
  [0, 1, 7, 8, 9, 15, 255]
}

///|
/// E52-unary の body: abs/neg を E52 の単項ベクタへ、popcnt を popcnt ベクタへ
/// 適用し、各結果の全 16 lane を順序依存 i64 チェックサムへ畳む。
fn e2e_e52_unary_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00] // i64.const 0（acc）
  e2e_e51_vconst(b, e2e_e52_unary_vec())
  b.append([0xFD, 0x60]) // i8x16.abs
  e2e_e51_fold_i8x16(b)
  e2e_e51_vconst(b, e2e_e52_unary_vec())
  b.append([0xFD, 0x61]) // i8x16.neg
  e2e_e51_fold_i8x16(b)
  e2e_e51_vconst(b, e2e_e52_popcnt_vec())
  b.append([0xFD, 0x62]) // i8x16.popcnt
  e2e_e51_fold_i8x16(b)
  b
}

///|
/// E52 の二項演算 body: va/vb に subops を順に適用し、各結果の全 16 lane を
/// 順序依存 i64 チェックサムへ畳む。
fn e2e_e52_bin_body(
  va : Array[Int32],
  vb : Array[Int32],
  subops : Array[Int32],
) -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  for sub in subops {
    e2e_e51_vconst(b, va)
    e2e_e51_vconst(b, vb)
    b.append([0xFD, sub])
    e2e_e51_fold_i8x16(b)
  }
  b
}

///|
/// E52-addsub の body: add (0x6E) / sub (0x71) の wrap と、
/// add_sat_s (0x6F) / add_sat_u (0x70) / sub_sat_s (0x72) / sub_sat_u (0x73)
/// の飽和境界を同じ A/B に順に適用する。
fn e2e_e52_addsub_body() -> Array[Int32] {
  e2e_e52_bin_body(e2e_e52_bin_a(), e2e_e52_bin_b(), [
    0x6E, 0x71, 0x6F, 0x70, 0x72, 0x73,
  ])
}

///|
/// E52-minmax-avgr の body: min_s (0x76) / min_u (0x77) / max_s (0x78) /
/// max_u (0x79) / avgr_u (0x7B) を同じ A/B に順に適用する。
fn e2e_e52_minmax_avgr_body() -> Array[Int32] {
  e2e_e52_bin_body(e2e_e52_minmax_a(), e2e_e52_minmax_b(), [
    0x76, 0x77, 0x78, 0x79, 0x7B,
  ])
}

///|
/// E52-shift の body: shift 入力（E52 の 16B）に count 0/1/7/8/9/15/255 を
/// i32.const で積み、sub（0x6B/0x6C/0x6D）を適用して各結果を畳む。
fn e2e_e52_shift_body(sub : Int32) -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let v = e2e_e52_shift_vec()
  for c in e2e_e52_shift_counts() {
    e2e_e51_vconst(b, v)
    e2e_i32_const(b, c)
    b.append([0xFD, sub])
    e2e_e51_fold_i8x16(b)
  }
  b
}

// SIMD S4c: 整数比較 36 命令（E53）。
//
// i8x16/i16x8/i32x4 の 10 演算（eq/ne/lt_s/lt_u/gt_s/gt_u/le_s/le_u/ge_s/ge_u）
// と i64x2 の符号付き 6 演算（eq/ne/lt_s/gt_s/le_s/ge_s）を data 無しの
// 1 関数で実行し、結果の V128 マスクを lane ごとに抽出して順序依存の i64
// チェックサムへ畳む。結果はスカラー比較の i32 0/1 ではなく lane 全ビット
// 1/0 のマスクなので、i8x16 は 0xFF/0x00、i16x8 は 0xFFFF/0x0000、i32x4 は
// 0xFFFFFFFF/0、i64x2 は全 1/0 がそのまま抽出値に現れる。
// 重みは 131^(位置+1)（mod 2^64）で、全演算・全 lane を通した通し番号を
// 使うため、演算の入れ替え・lane の入れ替え・マスク幅の誤りを検出できる。
// s/u の境界（0x00/0x01、0x7F/0x80、0xFF/0x00、0x7FFF/0x8000、
// 0x7FFFFFFF/0x80000000、0x7FFF.../0x8000...、-1/0）を lane に割り当てる。
// ---------------------------------------------------------------------------

///|
/// E53 の i8x16 入力 A。境界（0x00/0x01、0x7F/0x80、0xFF/0x00）と等値
/// （0x80/0x80、0xFF/0xFF、0x00/0x00、0x7F/0x7F）、s/u で大小が逆転する組
/// （0x00/0x80、0x7F/0xFF、0x55/0xAA）を 16 lane に割り当てる。
fn e2e_e53_i8_a() -> Array[Int32] {
  [
    0x00, 0x01, 0x7F, 0x80, 0xFF, 0x00, 0x80, 0xFF, 0x00, 0x7F, 0x01, 0xFE, 0x80,
    0x00, 0x7F, 0x55,
  ]
}

///|
/// E53 の i8x16 入力 B。A と組で lane 0/1（0 vs 1）、2/3（0x7F vs 0x80）、
/// 4/5（0xFF vs 0x00）の s/u 差、6-9 の等値、10-15 の大小を作る。
fn e2e_e53_i8_b() -> Array[Int32] {
  [
    0x01, 0x00, 0x80, 0x7F, 0x00, 0xFF, 0x80, 0xFF, 0x00, 0x7F, 0x02, 0xFF, 0xFF,
    0x80, 0xFF, 0xAA,
  ]
}

///|
/// E53 の i16x8 入力 A（LE 16B）。lane 0/1 は 0/1、2/3 は 0x7FFF/0x8000、
/// 4/5 は 0xFFFF/0x0000（s/u で大小が逆転）、6/7 は等値（0x8000/0x8000、
/// 0x7FFF/0x7FFF）。
fn e2e_e53_i16_a() -> Array[Int32] {
  [
    0x00, 0x00, 0x01, 0x00, 0xFF, 0x7F, 0x00, 0x80, 0xFF, 0xFF, 0x00, 0x00, 0x00,
    0x80, 0xFF, 0x7F,
  ]
}

///|
/// E53 の i16x8 入力 B（LE 16B）。A と組で 0x0000/0x0001、0x7FFF/0x8000、
/// 0xFFFF/0x0000、等値 0x8000/0x8000 と 0x7FFF/0x7FFF を作る。
fn e2e_e53_i16_b() -> Array[Int32] {
  [
    0x01, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0x7F, 0x00, 0x00, 0xFF, 0xFF, 0x00,
    0x80, 0xFF, 0x7F,
  ]
}

///|
/// E53 の i32x4 入力 A（LE 16B）。lane 0: 0、lane 1: 0x7FFFFFFF、
/// lane 2: 0xFFFFFFFF（-1）、lane 3: 0x80000000。
fn e2e_e53_i32_a() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0x00,
    0x00, 0x00, 0x80,
  ]
}

///|
/// E53 の i32x4 入力 B（LE 16B）。lane 0: 1、lane 1: 0x80000000、
/// lane 2: 0、lane 3: 0x80000000（等値）。
fn e2e_e53_i32_b() -> Array[Int32] {
  [
    0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x80,
  ]
}

///|
/// E53 の i64x2 入力対 1 の A（LE 16B）。lane 0 = 0x7FFFFFFFFFFFFFFF、
/// lane 1 = 0xFFFFFFFFFFFFFFFF（-1）。
fn e2e_e53_i64_a1() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E53 の i64x2 入力対 1 の B。lane 0 = 0x8000000000000000、
/// lane 1 = 0（-1 対 0 の符号付き境界）。
fn e2e_e53_i64_b1() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E53 の i64x2 入力対 2（等値用）。lane 0 = 0x8000000000000000（負の最小値）、
/// lane 1 = 0。eq の真（全 1）と ne の偽（0）、le/ge の真を確認する。
fn e2e_e53_i64_eq() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E53 のチェックサム畳み込み（i32 値）: スタック `[acc(i64), v(i32)]` を
/// `acc + v * 131^(index+1)` にする（v は `i64.extend_i32_s` で符号拡張）。
/// E51/E52 の `e2e_e51_acc` と違い、演算と lane の通し番号を重みに使うため
/// 演算の順序入れ替えも検出できる。
fn e2e_e53_acc_i32(b : Array[Int32], index : Int32) -> Unit {
  b.push(0xAC) // i64.extend_i32_s
  b.push(0x42) // i64.const weight
  b.append(e2e_sleb64(e2e_e51_weight(index)))
  b.push(0x7E) // i64.mul
  b.push(0x7C) // i64.add
}

///|
/// E53 のチェックサム畳み込み（i64 値、i64x2 用）: スタック `[acc(i64), v(i64)]`
/// を `acc + v * 131^(index+1)` にする。
fn e2e_e53_acc_i64(b : Array[Int32], index : Int32) -> Unit {
  b.push(0x42) // i64.const weight
  b.append(e2e_sleb64(e2e_e51_weight(index)))
  b.push(0x7E) // i64.mul
  b.push(0x7C) // i64.add
}

///|
/// E53: スタック上の v128 マスクを local 0 へ保存し、i8x16 lane 0..15 を
/// `i8x16.extract_lane_u` で取り出す。マスクは lane ごとに 0xFF/0x00 なので
/// 抽出値は 255/0 になる。重みは演算番号 `op_i` と lane の通し番号。
fn e2e_e53_fold_i8x16(b : Array[Int32], op_i : Int32) -> Unit {
  b.append([0x21, 0x00]) // local.set 0
  for lane = 0; lane < 16; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x16, lane])
    e2e_e53_acc_i32(b, op_i * 16 + lane)
  }
}

///|
/// E53: i16x8 マスク（0xFFFF/0x0000）の全 8 lane を
/// `i16x8.extract_lane_u` で取り出して畳み込む。
fn e2e_e53_fold_i16x8(b : Array[Int32], op_i : Int32) -> Unit {
  b.append([0x21, 0x00])
  for lane = 0; lane < 8; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x19, lane])
    e2e_e53_acc_i32(b, op_i * 8 + lane)
  }
}

///|
/// E53: i32x4 マスク（0xFFFFFFFF/0）の全 4 lane を `i32x4.extract_lane` で
/// 取り出して畳み込む（0xFFFFFFFF は i32 -1 として i64 へ符号拡張される）。
fn e2e_e53_fold_i32x4(b : Array[Int32], op_i : Int32) -> Unit {
  b.append([0x21, 0x00])
  for lane = 0; lane < 4; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x1B, lane])
    e2e_e53_acc_i32(b, op_i * 4 + lane)
  }
}

///|
/// E53: i64x2 マスク（全 1/0）の 2 lane を `i64x2.extract_lane` で取り出して
/// 畳み込む。全 1 は i64 -1 としてそのまま掛け加える。`pos` は結果ベクタの
/// 通し番号（重みは `pos * 2 + lane`）。
fn e2e_e53_fold_i64x2(b : Array[Int32], pos : Int32) -> Unit {
  b.append([0x21, 0x00])
  for lane = 0; lane < 2; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x1D, lane])
    e2e_e53_acc_i64(b, pos * 2 + lane)
  }
}

///|
/// E53-i8x16 の body: i8x16 の eq/ne/lt_s/lt_u/gt_s/gt_u/le_s/le_u/ge_s/ge_u
/// （0x23-0x2C）を A/B に順に適用し、各 V128 マスクの全 16 lane を畳み込む。
fn e2e_e53_i8x16_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00] // i64.const 0（acc）
  let va = e2e_e53_i8_a()
  let vb = e2e_e53_i8_b()
  for op_i = 0; op_i < 10; op_i = op_i + 1 {
    e2e_e51_vconst(b, va)
    e2e_e51_vconst(b, vb)
    b.append([0xFD, 0x23 + op_i])
    e2e_e53_fold_i8x16(b, op_i)
  }
  b
}

///|
/// E53-i16x8 の body: i16x8 の 10 比較（0x2D-0x36）を A/B に順に適用し、
/// 各 V128 マスクの全 8 lane（0xFFFF/0x0000）を畳み込む。
fn e2e_e53_i16x8_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let va = e2e_e53_i16_a()
  let vb = e2e_e53_i16_b()
  for op_i = 0; op_i < 10; op_i = op_i + 1 {
    e2e_e51_vconst(b, va)
    e2e_e51_vconst(b, vb)
    b.append([0xFD, 0x2D + op_i])
    e2e_e53_fold_i16x8(b, op_i)
  }
  b
}

///|
/// E53-i32x4 の body: i32x4 の 10 比較（0x37-0x40）を A/B に順に適用し、
/// 各 V128 マスクの全 4 lane（0xFFFFFFFF/0）を畳み込む。
fn e2e_e53_i32x4_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let va = e2e_e53_i32_a()
  let vb = e2e_e53_i32_b()
  for op_i = 0; op_i < 10; op_i = op_i + 1 {
    e2e_e51_vconst(b, va)
    e2e_e51_vconst(b, vb)
    b.append([0xFD, 0x37 + op_i])
    e2e_e53_fold_i32x4(b, op_i)
  }
  b
}

///|
/// E53-i64x2 の body: i64x2 の符号付き 6 比較（0xD6-0xDB）を 2 組の入力
/// （境界 0x7FFF.../0x8000... と -1/0、等値 0x8000.../0x8000... と 0/0）へ
/// 順に適用し、各 V128 マスクの 2 lane（全 1/0）を `i64x2.extract_lane` で
/// 取り出して畳み込む。subopcode 0xD6-0xDB は ULEB128 で 2 バイト。
fn e2e_e53_i64x2_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let a1 = e2e_e53_i64_a1()
  let b1 = e2e_e53_i64_b1()
  let eq = e2e_e53_i64_eq()
  for op_i = 0; op_i < 6; op_i = op_i + 1 {
    for pair_i = 0; pair_i < 2; pair_i = pair_i + 1 {
      let va = if pair_i == 0 { a1 } else { eq }
      let vb = if pair_i == 0 { b1 } else { eq }
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      b.append([0xFD])
      b.append(e2e_uleb(0xD6 + op_i))
      e2e_e53_fold_i64x2(b, op_i * 2 + pair_i)
    }
  }
  b
}

// SIMD S4d: i16x8 整数演算 18 命令（E54）。
//
// abs/neg/q15mulr_sat_s・shift 3・add/sub と飽和・mul・min/max・avgr_u を
// data 不要の 1 関数ずつで実行し、結果の全 8 lane を `i16x8.extract_lane_u` で
// 取り出して順序依存の i64 チェックサム（重み 131^(演算番号*8+lane+1)、
// mod 2^64）へ畳む。i16x8 の subopcode はすべて 0x80 以上なので ULEB128 の
// 2 バイト表記で積む。境界は -32768 (0x8000) / 32767 (0x7FFF) / 65535 /
// 0 / 1、飽和は 32767+1・-32768-1・65535+1・0-65535、wrap は
// 0x8000*2・0x7FFF*0x7FFF・0x8000*0x8000 を lane に割り当てる。
// ---------------------------------------------------------------------------

///|
/// E54: i16x8 の 0xFD subopcode（すべて 0x80 以上 = ULEB128 2 バイト）を積む。
fn e2e_e54_op(b : Array[Int32], sub : Int32) -> Unit {
  b.push(0xFD)
  b.append(e2e_uleb(sub))
}

///|
/// E54-unary の入力（LE 16B, 8 lane）: -32768 (0x8000) / 32767 (0x7FFF) /
/// -1 (0xFFFF) / 0 / 1 / -32767 (0x8001) / 0x7FFE / 2。abs と neg が
/// -32768 を 0x8000 のまま返す（wrap）境界を含む。
fn e2e_e54_unary_vec() -> Array[Int32] {
  [
    0x00, 0x80, 0xFF, 0x7F, 0xFF, 0xFF, 0x00, 0x00, 0x01, 0x00, 0x01, 0x80, 0xFE,
    0x7F, 0x02, 0x00,
  ]
}

///|
/// E54-addsub の入力 A（LE 16B）。B と組で lane ごとに add/sub の wrap と
/// 飽和境界（32767+1、-32768+(-1)、32767+32767、65535+1、-32768+(-32768)、
/// 0+65535、-32768-1、16384+16384）を割り当てる。
fn e2e_e54_addsub_a() -> Array[Int32] {
  [
    0xFF, 0x7F, 0x00, 0x80, 0xFF, 0x7F, 0xFF, 0xFF, 0x00, 0x80, 0x00, 0x00, 0x00,
    0x80, 0x00, 0x40,
  ]
}

///|
/// E54-addsub の入力 B（LE 16B）。lane 0 の 32767+1 が add_sat_s で 32767、
/// add_sat_u で 32768、lane 2 の 32767+32767 が signed 飽和、lane 3 の
/// 65535+1 が unsigned 飽和、lane 4 の -32768+(-32768) が signed 飽和、
/// lane 6 の -32768-1 が signed 飽和になる。
fn e2e_e54_addsub_b() -> Array[Int32] {
  [
    0x01, 0x00, 0xFF, 0xFF, 0xFF, 0x7F, 0x01, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0x01,
    0x00, 0x00, 0x40,
  ]
}

///|
/// E54-minmax-avgr の入力 A（LE 16B）。signed/unsigned で大小が逆転する組
/// （0x8000 vs 0x7FFF、0xFFFF vs 0x0000、0xAAAA vs 0x5555）と、avgr_u の
/// 65535+65535 / 1+2 / 0+0 を含む。
fn e2e_e54_minmax_a() -> Array[Int32] {
  [
    0x00, 0x80, 0xFF, 0xFF, 0x01, 0x00, 0xFF, 0x7F, 0xAA, 0xAA, 0xFF, 0xFF, 0x01,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E54-minmax-avgr の入力 B（LE 16B）。A と組で min_s/min_u/max_s/max_u が
/// signed/unsigned で食い違う lane を作り、lane 5 の 65535+65535 は
/// avgr_u が 65535、lane 6 の 1+2 は 2、lane 7 の 0+0 は 0 になる。
fn e2e_e54_minmax_b() -> Array[Int32] {
  [
    0xFF, 0x7F, 0x00, 0x00, 0x00, 0x80, 0x00, 0x80, 0x55, 0x55, 0xFF, 0xFF, 0x02,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E54-mul の入力 A（LE 16B）。0x8000*2 / 0x7FFF*0x7FFF / 0xFFFF*0xFFFF /
/// 0x8000*0x8000 / 0x4000*4 / 0xFFFF*2 / 0x7FFF*2 / 0x8000*0xFFFF の
/// i16 下位 16bit wrap を固定する。
fn e2e_e54_mul_a() -> Array[Int32] {
  [
    0x00, 0x80, 0xFF, 0x7F, 0xFF, 0xFF, 0x00, 0x80, 0x00, 0x40, 0xFF, 0xFF, 0xFF,
    0x7F, 0x00, 0x80,
  ]
}

///|
/// E54-mul の入力 B（LE 16B）。A と組で 0x8000*2 = 0、0x7FFF*0x7FFF = 1、
/// 0xFFFF*0xFFFF = 1、0x8000*0x8000 = 0、0x4000*4 = 0、0xFFFF*2 = 0xFFFE、
/// 0x7FFF*2 = 0xFFFE、0x8000*0xFFFF = 0x8000 を作る。
fn e2e_e54_mul_b() -> Array[Int32] {
  [
    0x02, 0x00, 0xFF, 0x7F, 0xFF, 0xFF, 0x00, 0x80, 0x04, 0x00, 0x02, 0x00, 0x02,
    0x00, 0xFF, 0xFF,
  ]
}

///|
/// E54-q15mulr の入力 A（LE 16B）。-32768 (0x8000) / 0x4000 の丸め /
/// 1*0x4000 = 0.5 の切り上げ / 0x7FFF の正の境界 / -32768*0x7FFF の
/// 負の境界 / -1*0x7FFF / -32768*(-1) を含む。
fn e2e_e54_q15_a() -> Array[Int32] {
  [
    0x00, 0x80, 0x00, 0x40, 0x01, 0x00, 0x00, 0x40, 0xFF, 0x7F, 0x00, 0x80, 0xFF,
    0xFF, 0x00, 0x80,
  ]
}

///|
/// E54-q15mulr の入力 B（LE 16B）。(-32768)*(-32768) は +32768 に丸まり
/// 0x7FFF へ飽和する（q15mulr_sat_s で唯一の飽和入力）。0x4000*0x4000 は
/// 0x2000、0x4000*1 は丸めで 1、0x7FFF*0x7FFF は 0x7FFE になる。
fn e2e_e54_q15_b() -> Array[Int32] {
  [
    0x00, 0x80, 0x00, 0x40, 0x00, 0x40, 0x01, 0x00, 0xFF, 0x7F, 0xFF, 0x7F, 0xFF,
    0x7F, 0xFF, 0xFF,
  ]
}

///|
/// E54-shift の入力（LE 16B）。符号ビットを持つ lane（0x8000/0xFFFF/0x8001/
/// 0xFFFE/0x5555）と持たない lane（0x7FFF/0x0001/0x0000）を混在させ、
/// shl の桁落ち・shr_s の符号拡張・shr_u のゼロ拡張を区別する。
fn e2e_e54_shift_vec() -> Array[Int32] {
  [
    0x00, 0x80, 0xFF, 0x7F, 0xFF, 0xFF, 0x01, 0x00, 0x01, 0x80, 0x00, 0x00, 0xFE,
    0xFF, 0x55, 0x55,
  ]
}

///|
/// E54-shift の count。0/1/8/15（通常）と 16/17/255（仕様の `count & 15` で
/// 0/1/15 にマスクされる境界）を含む。
fn e2e_e54_shift_counts() -> Array[Int32] {
  [0, 1, 8, 15, 16, 17, 255]
}

///|
/// E54 のチェックサム畳み込み: スタック上の i16x8 結果を local 0 へ保存し、
/// 全 8 lane を `i16x8.extract_lane_u`（0xFD 0x19）で取り出して
/// `acc + v * 131^(op_i*8+lane+1)` にする（v は `i64.extend_i32_s`、重みは
/// Int64 の mod 2^64）。重みが演算番号と lane に依存するため、演算順の
/// 入れ替えや lane の取り違えでも最終値が変わる。
fn e2e_e54_fold_i16x8(b : Array[Int32], op_i : Int32) -> Unit {
  b.append([0x21, 0x00]) // local.set 0
  for lane = 0; lane < 8; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x19, lane]) // local.get 0; extract_lane_u
    b.push(0xAC) // i64.extend_i32_s
    b.push(0x42) // i64.const weight
    b.append(e2e_sleb64(e2e_e51_weight(op_i * 8 + lane)))
    b.push(0x7E) // i64.mul
    b.push(0x7C) // i64.add
  }
}

///|
/// E54-unary の body: abs (0x80) / neg (0x81) を E54 の単項ベクタへ適用し、
/// 各結果の全 8 lane を順序依存 i64 チェックサムへ畳む。
fn e2e_e54_unary_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00] // i64.const 0（acc）
  for i, sub in [0x80, 0x81] {
    e2e_e51_vconst(b, e2e_e54_unary_vec())
    e2e_e54_op(b, sub)
    e2e_e54_fold_i16x8(b, i)
  }
  b
}

///|
/// E54 の二項演算 body: va/vb に subops を順に適用し、各結果の全 8 lane を
/// 順序依存 i64 チェックサムへ畳む（演算番号が重みに載る）。
fn e2e_e54_bin_body(
  va : Array[Int32],
  vb : Array[Int32],
  subops : Array[Int32],
) -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  for i, sub in subops {
    e2e_e51_vconst(b, va)
    e2e_e51_vconst(b, vb)
    e2e_e54_op(b, sub)
    e2e_e54_fold_i16x8(b, i)
  }
  b
}

///|
/// E54-addsub の body: add (0x8E) / sub (0x91) の wrap と、
/// add_sat_s (0x8F) / add_sat_u (0x90) / sub_sat_s (0x92) / sub_sat_u (0x93)
/// の飽和境界を同じ A/B に順に適用する。
fn e2e_e54_addsub_body() -> Array[Int32] {
  e2e_e54_bin_body(e2e_e54_addsub_a(), e2e_e54_addsub_b(), [
    0x8E, 0x91, 0x8F, 0x90, 0x92, 0x93,
  ])
}

///|
/// E54-minmax-avgr の body: min_s (0x96) / min_u (0x97) / max_s (0x98) /
/// max_u (0x99) / avgr_u (0x9B) を同じ A/B に順に適用する。
fn e2e_e54_minmax_avgr_body() -> Array[Int32] {
  e2e_e54_bin_body(e2e_e54_minmax_a(), e2e_e54_minmax_b(), [
    0x96, 0x97, 0x98, 0x99, 0x9B,
  ])
}

///|
/// E54-mul の body: i16x8.mul (0x95) の i16 下位 16bit wrap を固定する。
fn e2e_e54_mul_body() -> Array[Int32] {
  e2e_e54_bin_body(e2e_e54_mul_a(), e2e_e54_mul_b(), [0x95])
}

///|
/// E54-q15mulr の body: i16x8.q15mulr_sat_s (0x82) の
/// `sat_s((a*b + 0x4000) >> 15)`（丸め・正の飽和）を固定する。
fn e2e_e54_q15_body() -> Array[Int32] {
  e2e_e54_bin_body(e2e_e54_q15_a(), e2e_e54_q15_b(), [0x82])
}

///|
/// E54-shift の body: shift 入力に count 0/1/8/15/16/17/255 を i32.const で
/// 積み、shl (0x8B) / shr_s (0x8C) / shr_u (0x8D) を適用して各結果を畳む。
fn e2e_e54_shift_body(sub : Int32) -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let v = e2e_e54_shift_vec()
  for i, c in e2e_e54_shift_counts() {
    e2e_e51_vconst(b, v)
    e2e_i32_const(b, c)
    e2e_e54_op(b, sub)
    e2e_e54_fold_i16x8(b, i)
  }
  b
}

// SIMD S4e: i32x4 / i64x2 整数演算 20 命令（E55）。
//
// i32x4 12 命令（abs/neg・shift 3・add/sub/mul・min/max の s/u）と i64x2 8 命令
// （abs/neg・shift 3・add/sub/mul）を data 不要・trap なしの 1 関数ずつで実行し、
// 結果の全 lane を `i32x4.extract_lane` / `i64x2.extract_lane` で取り出して
// 順序依存の i64 チェックサム（重み 131^(演算番号*lane数+lane+1)、mod 2^64）へ
// 畳む。i32x4 の境界は INT_MIN (0x80000000) の abs/neg wrap、add/sub/mul の
// 32-bit wrap（0x80000000*2、0xFFFFFFFF*0xFFFFFFFF）、min/max の s/u 境界
// （0x7FFFFFFF/0x80000000、0xFFFFFFFF/0）、shift count 0/1/16/31/32/33/255 の
// `& 31` と符号/ゼロ拡張。i64x2 は INT64_MIN (0x8000000000000000) の
// abs/neg wrap、add/sub/mul の 64-bit wrap（0x8000...*2、(-1)*(-1)）、
// shift count 0/1/32/63/64/65/255 の `& 63` と符号/ゼロ拡張。
// シフトのマスクは core simd ライブラリ（`i32x4_shl` 等は `shift & 31`、
// `i64x2_shl` 等は `shift & 63`）が行う。i32x4/i64x2 の subopcode はすべて
// 0x80 以上なので ULEB128 の 2 バイト表記で積む。
// ---------------------------------------------------------------------------

///|
/// E55: i32x4 / i64x2 の 0xFD subopcode（すべて 0x80 以上 = ULEB128 2 バイト）を
/// 積む。
fn e2e_e55_op(b : Array[Int32], sub : Int32) -> Unit {
  b.push(0xFD)
  b.append(e2e_uleb(sub))
}

///|
/// E55-i32x4-unary の入力 1（LE 16B, 4 lane）:
/// 0x80000000 / 0x7FFFFFFF / 0xFFFFFFFF / 0x80000001。abs/neg が INT_MIN を
/// 0x80000000 のまま返す wrap 境界と -1 / -INT_MAX を含む。
fn e2e_e55_i32x4_unary_v1() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0x01,
    0x00, 0x00, 0x80,
  ]
}

///|
/// E55-i32x4-unary の入力 2（LE 16B, 4 lane）:
/// 0 / 1 / 0x7FFFFFFE / 0x40000000。0 と正の境界（sign なし）を含む。
fn e2e_e55_i32x4_unary_v2() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0xFE, 0xFF, 0xFF, 0x7F, 0x00,
    0x00, 0x00, 0x40,
  ]
}

///|
/// E55-i32x4-addsub の入力 A1（LE 16B）:
/// 0x7FFFFFFF / 0x80000000 / 0xFFFFFFFF / 0。B1 と組で 0x7FFFFFFF+1、
/// 0x80000000+0x80000000、0xFFFFFFFF+0xFFFFFFFF の 32-bit wrap を作る。
fn e2e_e55_i32x4_addsub_a1() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0x7F, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0x00,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E55-i32x4-addsub の入力 B1（LE 16B）:
/// 1 / 0x80000000 / 0xFFFFFFFF / 0xFFFFFFFF。
fn e2e_e55_i32x4_addsub_b1() -> Array[Int32] {
  [
    0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E55-i32x4-addsub の入力 A2（LE 16B）:
/// 0x80000000 / 0xFFFFFFFE / 0x00000001 / 0x7FFFFFFF。B2 と組で
/// 0x80000000+0x7FFFFFFF=0xFFFFFFFF、0xFFFFFFFE+2=0、1+(-1)=0、
/// 0x7FFFFFFF+(-1)=0x7FFFFFFE と、sub の負側/正側 wrap を作る。
fn e2e_e55_i32x4_addsub_a2() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x80, 0xFE, 0xFF, 0xFF, 0xFF, 0x01, 0x00, 0x00, 0x00, 0xFF,
    0xFF, 0xFF, 0x7F,
  ]
}

///|
/// E55-i32x4-addsub の入力 B2（LE 16B）:
/// 0x7FFFFFFF / 2 / 0xFFFFFFFF / 0xFFFFFFFF。
fn e2e_e55_i32x4_addsub_b2() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0x7F, 0x02, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E55-i32x4-mul の入力 A1（LE 16B）:
/// 0x80000000 / 0xFFFFFFFF / 0x7FFFFFFF / 0x12345678。B1 と組で
/// 0x80000000*2=0、0xFFFFFFFF*0xFFFFFFFF=1、0x7FFFFFFF*0x7FFFFFFF=1、
/// 0x12345678*0x9ABCDEF0=0x242D2080 の 32-bit wrap を作る。
fn e2e_e55_i32x4_mul_a1() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0x78,
    0x56, 0x34, 0x12,
  ]
}

///|
/// E55-i32x4-mul の入力 B1（LE 16B）:
/// 2 / 0xFFFFFFFF / 0x7FFFFFFF / 0x9ABCDEF0。
fn e2e_e55_i32x4_mul_b1() -> Array[Int32] {
  [
    0x02, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0xF0,
    0xDE, 0xBC, 0x9A,
  ]
}

///|
/// E55-i32x4-mul の入力 A2（LE 16B）:
/// 0x00010000 / 0 / 1 / 0xFFFFFFFF。B2 と組で 0x10000*0x10000=0（2^32）、
/// 0*x=0、1*(-1)=0xFFFFFFFF、(-1)*3=0xFFFFFFFD を作る。
fn e2e_e55_i32x4_mul_a2() -> Array[Int32] {
  [
    0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E55-i32x4-mul の入力 B2（LE 16B）:
/// 0x00010000 / 0xFFFFFFFF / 0xFFFFFFFF / 3。
fn e2e_e55_i32x4_mul_b2() -> Array[Int32] {
  [
    0x00, 0x00, 0x01, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x03,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E55-i32x4-minmax の入力 A1（LE 16B）:
/// 0x80000000 / 0x7FFFFFFF / 0xFFFFFFFF / 0。B1 と組で signed/unsigned で
/// 大小が逆転する組（0x80000000 vs 0x7FFFFFFF、0xFFFFFFFF vs 0）を作る。
fn e2e_e55_i32x4_minmax_a1() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0x00,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E55-i32x4-minmax の入力 B1（LE 16B）:
/// 0x7FFFFFFF / 0x80000000 / 0 / 0xFFFFFFFF（A1 の各 lane の逆順）。
fn e2e_e55_i32x4_minmax_b1() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0x7F, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E55-i32x4-minmax の入力 A2（LE 16B）:
/// 0x80000000 / 0x80000000 / 0x7FFFFFFF / 0xFFFFFFFF。B2 と組で等値
/// （min/max が同じ値）と正負の境界を確認する。
fn e2e_e55_i32x4_minmax_a2() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E55-i32x4-minmax の入力 B2（LE 16B）:
/// 0x80000000 / 0x7FFFFFFF / 0x7FFFFFFF / 0xFFFFFFFF（lane 0 と 3 が等値、
/// lane 1 と 2 が signed 境界）。
fn e2e_e55_i32x4_minmax_b2() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E55-i32x4-shift の入力（LE 16B）:
/// 0x80000001 / 0x7FFFFFFF / 0xFFFFFFFF / 0x12345678。符号ビットを持つ lane と
/// 持たない lane を混在させ、shl の桁落ち・shr_s の符号拡張・shr_u の
/// ゼロ拡張を区別する。
fn e2e_e55_i32x4_shift_vec() -> Array[Int32] {
  [
    0x01, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0x78,
    0x56, 0x34, 0x12,
  ]
}

///|
/// E55-i32x4-shift の count。0/1/16/31（通常）と 32/33/255（仕様の `count & 31`
/// で 0/1/31 にマスクされる境界）を含む。
fn e2e_e55_i32x4_shift_counts() -> Array[Int32] {
  [0, 1, 16, 31, 32, 33, 255]
}

///|
/// E55-i64x2-unary の入力 1（LE 16B, 2 lane）:
/// 0x8000000000000000 / 0x7FFFFFFFFFFFFFFF。abs/neg が INT64_MIN を
/// 0x8000000000000000 のまま返す wrap 境界を含む。
fn e2e_e55_i64x2_unary_v1() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0x7F,
  ]
}

///|
/// E55-i64x2-unary の入力 2（LE 16B, 2 lane）:
/// 0xFFFFFFFFFFFFFFFF (-1) / 1。neg(-1)=1、abs(-1)=1 と正の値の非変更を確認する。
fn e2e_e55_i64x2_unary_v2() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x01, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E55-i64x2-addsub の入力 A1（LE 16B）:
/// 0x7FFFFFFFFFFFFFFF / 0x8000000000000000。B1 と組で 0x7FFF...+1 が
/// 0x8000... へ wrap、0x8000...+0x8000... が 0 へ wrap する。
fn e2e_e55_i64x2_addsub_a1() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x80,
  ]
}

///|
/// E55-i64x2-addsub の入力 B1（LE 16B）:
/// 0x0000000000000001 / 0x8000000000000000。
fn e2e_e55_i64x2_addsub_b1() -> Array[Int32] {
  [
    0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x80,
  ]
}

///|
/// E55-i64x2-addsub の入力 A2（LE 16B）:
/// 0xFFFFFFFFFFFFFFFF (-1) / 0。B2 と組で (-1)+(-1)=0xFFFFFFFFFFFFFFFE、
/// 0+(-1)=0xFFFFFFFFFFFFFFFF、(-1)-(-1)=0、0-(-1)=1 を作る。
fn e2e_e55_i64x2_addsub_a2() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E55-i64x2-addsub の入力 B2（LE 16B）:
/// 0xFFFFFFFFFFFFFFFF / 0xFFFFFFFFFFFFFFFF。
fn e2e_e55_i64x2_addsub_b2() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E55-i64x2-mul の入力 A1（LE 16B）:
/// 0x8000000000000000 / 0xFFFFFFFFFFFFFFFF (-1)。B1 と組で
/// INT64_MIN*2 の wrap（0）と (-1)*(-1)=1 を作る。
fn e2e_e55_i64x2_mul_a1() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E55-i64x2-mul の入力 B1（LE 16B）:
/// 0x0000000000000002 / 0xFFFFFFFFFFFFFFFF。
fn e2e_e55_i64x2_mul_b1() -> Array[Int32] {
  [
    0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E55-i64x2-mul の入力 A2（LE 16B）:
/// 0x7FFFFFFFFFFFFFFF / 0x123456789ABCDEF0。B2 と組で
/// 0x7FFF...*0x7FFF... の下位 64bit（1）と任意パターンの 64-bit wrap を作る。
fn e2e_e55_i64x2_mul_a2() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0xF0, 0xDE, 0xBC, 0x9A, 0x78,
    0x56, 0x34, 0x12,
  ]
}

///|
/// E55-i64x2-mul の入力 B2（LE 16B）:
/// 0x7FFFFFFFFFFFFFFF / 0xFEDCBA9876543210。
fn e2e_e55_i64x2_mul_b2() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0x10, 0x32, 0x54, 0x76, 0x98,
    0xBA, 0xDC, 0xFE,
  ]
}

///|
/// E55-i64x2-shift の入力（LE 16B）:
/// 0x8000000000000001 / 0x7FFFFFFFFFFFFFFF。符号ビットを持つ lane と持たない
/// lane を混在させ、shl の桁落ち・shr_s の符号拡張・shr_u のゼロ拡張を区別する。
fn e2e_e55_i64x2_shift_vec() -> Array[Int32] {
  [
    0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0x7F,
  ]
}

///|
/// E55-i64x2-shift の count。0/1/32/63（通常）と 64/65/255（仕様の `count & 63`
/// で 0/1/63 にマスクされる境界）を含む。
fn e2e_e55_i64x2_shift_counts() -> Array[Int32] {
  [0, 1, 32, 63, 64, 65, 255]
}

///|
/// E55 のチェックサム畳み込み（i32x4）: スタック上の結果を local 0 へ保存し、
/// 全 4 lane を `i32x4.extract_lane`（0xFD 0x1B）で取り出して
/// `acc + v * 131^(op_i*4+lane+1)` にする（v は `i64.extend_i32_s`）。
fn e2e_e55_fold_i32x4(b : Array[Int32], op_i : Int32) -> Unit {
  b.append([0x21, 0x00]) // local.set 0
  for lane = 0; lane < 4; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x1B, lane]) // local.get 0; i32x4.extract_lane
    e2e_e53_acc_i32(b, op_i * 4 + lane)
  }
}

///|
/// E55 のチェックサム畳み込み（i64x2）: スタック上の結果を local 0 へ保存し、
/// 全 2 lane を `i64x2.extract_lane`（0xFD 0x1D）で取り出して
/// `acc + v * 131^(op_i*2+lane+1)` にする。
fn e2e_e55_fold_i64x2(b : Array[Int32], op_i : Int32) -> Unit {
  b.append([0x21, 0x00])
  for lane = 0; lane < 2; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x1D, lane])
    e2e_e53_acc_i64(b, op_i * 2 + lane)
  }
}

///|
/// E55-i32x4-unary の body: abs (0xA0) / neg (0xA1) を 2 つの入力ベクタへ順に
/// 適用し、各結果の全 4 lane を順序依存 i64 チェックサムへ畳む（op_i は 0..3）。
fn e2e_e55_i32x4_unary_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00] // i64.const 0（acc）
  let vecs = [e2e_e55_i32x4_unary_v1(), e2e_e55_i32x4_unary_v2()]
  let mut op_i = 0
  for sub in [0xA0, 0xA1] {
    for v in vecs {
      e2e_e51_vconst(b, v)
      e2e_e55_op(b, sub)
      e2e_e55_fold_i32x4(b, op_i)
      op_i += 1
    }
  }
  b
}

///|
/// E55 の i32x4 二項演算 body: (A, B) の組を pairs に並べ、各 pair へ subops を
/// 順に適用して、各結果の全 4 lane を順序依存 i64 チェックサムへ畳む
/// （op_i は pair × subop の通し番号）。
fn e2e_e55_i32x4_bin_body(
  pairs : Array[(Array[Int32], Array[Int32])],
  subops : Array[Int32],
) -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut op_i = 0
  for pair in pairs {
    let (va, vb) = pair
    for sub in subops {
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e55_op(b, sub)
      e2e_e55_fold_i32x4(b, op_i)
      op_i += 1
    }
  }
  b
}

///|
/// E55-i32x4-shift の body: shift 入力に count 0/1/16/31/32/33/255 を i32.const で
/// 積み、subop を適用して各結果の全 4 lane を畳む（op_i は count 番号）。
fn e2e_e55_i32x4_shift_body(sub : Int32) -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let v = e2e_e55_i32x4_shift_vec()
  for i, c in e2e_e55_i32x4_shift_counts() {
    e2e_e51_vconst(b, v)
    e2e_i32_const(b, c)
    e2e_e55_op(b, sub)
    e2e_e55_fold_i32x4(b, i)
  }
  b
}

///|
/// E55-i64x2-unary の body: abs (0xC0) / neg (0xC1) を 2 つの入力ベクタへ順に
/// 適用し、各結果の全 2 lane を順序依存 i64 チェックサムへ畳む（op_i は 0..3）。
fn e2e_e55_i64x2_unary_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let vecs = [e2e_e55_i64x2_unary_v1(), e2e_e55_i64x2_unary_v2()]
  let mut op_i = 0
  for sub in [0xC0, 0xC1] {
    for v in vecs {
      e2e_e51_vconst(b, v)
      e2e_e55_op(b, sub)
      e2e_e55_fold_i64x2(b, op_i)
      op_i += 1
    }
  }
  b
}

///|
/// E55 の i64x2 二項演算 body: (A, B) の組を pairs に並べ、各 pair へ subops を
/// 順に適用して、各結果の全 2 lane を順序依存 i64 チェックサムへ畳む。
fn e2e_e55_i64x2_bin_body(
  pairs : Array[(Array[Int32], Array[Int32])],
  subops : Array[Int32],
) -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut op_i = 0
  for pair in pairs {
    let (va, vb) = pair
    for sub in subops {
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e55_op(b, sub)
      e2e_e55_fold_i64x2(b, op_i)
      op_i += 1
    }
  }
  b
}

///|
/// E55-i64x2-shift の body: shift 入力に count 0/1/32/63/64/65/255 を i32.const で
/// 積み、subop を適用して各結果の全 2 lane を畳む（op_i は count 番号）。
fn e2e_e55_i64x2_shift_body(sub : Int32) -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let v = e2e_e55_i64x2_shift_vec()
  for i, c in e2e_e55_i64x2_shift_counts() {
    e2e_e51_vconst(b, v)
    e2e_i32_const(b, c)
    e2e_e55_op(b, sub)
    e2e_e55_fold_i64x2(b, i)
  }
  b
}

// SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot の 33 命令（E56）。
//
// narrow 4（i8x16/i16x8 の s/u 飽和と 2 入力の連結順）、extend 12
// （i16x8/i32x4/i64x2 の low/high × s/u）、extmul 12（同じ 3 形状の low/high × s/u）、
// extadd_pairwise 4（i8x16→i16x8 と i16x8→i32x4 の s/u）、dot 1
// （i32x4.dot_i16x8_s）を data 不要・trap なしの 11 ケースで実行し、各結果の
// 全 lane を抽出して順序依存の i64 チェックサム（重み 131^(op_i*lane数+lane+1)、
// mod 2^64）へ畳む。narrow の `_u` は入力を符号付きとして 0..max に飽和し
// （-1/65535 などの負値は 0）、extend の `_s`/`_u` は符号/ゼロ拡張を区別する。
// subopcode は 0x65/0x66/0x7C-0x7F が 1 バイト、0x85 以上が ULEB128 2 バイト。
// ---------------------------------------------------------------------------

///|
/// E56: S4f の 0xFD subopcode を積む（`e2e_uleb` が最小長で符号化する）。
fn e2e_e56_op(b : Array[Int32], sub : Int32) -> Unit {
  b.push(0xFD)
  b.append(e2e_uleb(sub))
}

///|
/// E56-narrow-i8x16 の入力 A（i16x8 LE 16B）: 127 / 128 / -128 / -129 / 255 / -1 /
/// 32767 / -32768。`_s` の飽和境界（127/128/-128/-129）と `_u` で 255 が
/// 127 に飽和しないこと、負値（-128/-1/-32768）が 0 になることを作る。
fn e2e_e56_narrow_i8_a() -> Array[Int32] {
  [
    0x7F, 0x00, 0x80, 0x00, 0x80, 0xFF, 0x7F, 0xFF, 0xFF, 0x00, 0xFF, 0xFF, 0xFF,
    0x7F, 0x00, 0x80,
  ]
}

///|
/// E56-narrow-i8x16 の入力 B（i16x8 LE 16B）: 0 / 256 / 65535(-1) / 126 / 254 /
/// -256 / 1 / -2。A と値域が異なるため、2 入力の連結順（A が下位 8 lane、
/// B が上位 8 lane）を入れ替えるとチェックサムが変わる。65535 は i16 として -1
/// なので `_u` では 0 に飽和する。
fn e2e_e56_narrow_i8_b() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x01, 0xFF, 0xFF, 0x7E, 0x00, 0xFE, 0x00, 0x00, 0xFF, 0x01,
    0x00, 0xFE, 0xFF,
  ]
}

///|
/// E56-narrow-i16x8 の入力対 1 A（i32x4 LE 16B）: 32767 / 32768 / -32768 /
/// -32769。`_s` の 16-bit 飽和境界と `_u` の 32768 非飽和・負値 0 を作る。
fn e2e_e56_narrow_i16_a1() -> Array[Int32] {
  [
    0x7F, 0x00, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF,
    0x7F, 0xFF, 0xFF,
  ]
}

///|
/// E56-narrow-i16x8 の入力対 1 B: -1 / 65535 / 65536 / -2147483648。
/// `_u` の上限 65535 と上限超過、`_s` の 65535→32767 飽和、負値飽和を含む。
fn e2e_e56_narrow_i16_b1() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
    0x00, 0x00, 0x80,
  ]
}

///|
/// E56-narrow-i16x8 の入力対 2 A: 2147483647 / -2147483648 / 0 / 1。
/// `_s` の INT_MAX/INT_MIN 飽和と `_u` の負値 0 を作る。
fn e2e_e56_narrow_i16_a2() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0x7F, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x01,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E56-narrow-i16x8 の入力対 2 B: 65534 / -65536 / 254 / -256。
/// `_u` の 65534 非飽和と -65536→0、`_s` の -65536→-32768 飽和を含む。
fn e2e_e56_narrow_i16_b2() -> Array[Int32] {
  [
    0xFE, 0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFE, 0x00, 0x00, 0x00, 0x00,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E56-extend-i16x8 の入力（i8x16 LE 16B）: 下位 8 lane は 0x80/0xFF/0x7F/0x00/
/// 0x01/0xFE/0x81/0x7E、上位 8 lane は 0x10/0x9C/0x7F/0x80/0xF0/0x00/0xFF/0x01。
/// 符号ビットを持つ/持たない値と下位/上位で異なる値を混在させ、low/high と s/u の
/// 取り違えを全て検出できる。
fn e2e_e56_extend_i16_vec() -> Array[Int32] {
  [
    0x80, 0xFF, 0x7F, 0x00, 0x01, 0xFE, 0x81, 0x7E, 0x10, 0x9C, 0x7F, 0x80, 0xF0,
    0x00, 0xFF, 0x01,
  ]
}

///|
/// E56-extend-i32x4 の入力（i16x8 LE 16B）: 下位 4 lane は -32768/32767/-1/256、
/// 上位 4 lane は -32767/0/32766/-512。s の符号拡張と u のゼロ拡張を区別する。
fn e2e_e56_extend_i32_vec() -> Array[Int32] {
  [
    0x00, 0x80, 0xFF, 0x7F, 0xFF, 0xFF, 0x00, 0x01, 0x01, 0x80, 0x00, 0x00, 0xFE,
    0x7F, 0x00, 0xFE,
  ]
}

///|
/// E56-extend-i64x2 の入力（i32x4 LE 16B）: 0x80000000 / 0x7FFFFFFF /
/// 0xFFFFFFFF(-1) / 1。i64 への sign/zero extension を区別する
/// （0x80000000 は s で -2147483648、u で +2147483648）。
fn e2e_e56_extend_i64_vec() -> Array[Int32] {
  [
    0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0x01,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E56-extmul-i16x8 の入力 A（i8x16 LE 16B）: 下位 8 lane は -128/-1/127/-128/-1/
/// 1/-127/0、上位 8 lane は 127/-128/-2/15/-128/-1/2/-127。
fn e2e_e56_extmul_i16_a() -> Array[Int32] {
  [
    0x80, 0xFF, 0x7F, 0x80, 0xFF, 0x01, 0x81, 0x00, 0x7F, 0x80, 0xFE, 0x0F, 0x80,
    0xFF, 0x02, 0x81,
  ]
}

///|
/// E56-extmul-i16x8 の入力 B（i8x16 LE 16B）: A と組で -128*-128=16384、
/// 255*255=65025（u）、-1*-1=1（s）、127*127=16129、-128*127=-16256 等の境界を
/// 下位/上位の両半分に作る。
fn e2e_e56_extmul_i16_b() -> Array[Int32] {
  [
    0x80, 0xFF, 0x7F, 0x7F, 0x02, 0x80, 0xFF, 0x7F, 0x80, 0x80, 0x03, 0x80, 0x7F,
    0xFF, 0x03, 0xFF,
  ]
}

///|
/// E56-extmul-i32x4 の入力 A（i16x8 LE 16B）: 下位 4 lane は -32768/-1/32767/
/// -32768、上位 4 lane は 32767/-32768/2/-2。
fn e2e_e56_extmul_i32_a() -> Array[Int32] {
  [
    0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x7F, 0x00, 0x80, 0xFF, 0x7F, 0x00, 0x80, 0x02,
    0x00, 0xFE, 0xFF,
  ]
}

///|
/// E56-extmul-i32x4 の入力 B（i16x8 LE 16B）: 下位 4 lane は -32768/-1/32767/2、
/// 上位 4 lane は -32768/-32768/-32768/32767。A と組で -32768*-32768=
/// 1073741824、65535*65535=0xFFFE0001（u）、32767*32767、-1*-1=1（s）等を作る。
fn e2e_e56_extmul_i32_b() -> Array[Int32] {
  [
    0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x7F, 0x02, 0x00, 0x00, 0x80, 0x00, 0x80, 0x00,
    0x80, 0xFF, 0x7F,
  ]
}

///|
/// E56-extmul-i64x2 の入力 A（i32x4 LE 16B）: -1 / -2147483648 / 2147483647 / 2。
fn e2e_e56_extmul_i64_a() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0x7F, 0x02,
    0x00, 0x00, 0x00,
  ]
}

///|
/// E56-extmul-i64x2 の入力 B（i32x4 LE 16B）: -1 / -2147483648 / -2147483648 /
/// -1。A と組で (-1)*(-1)=1（s）と 0xFFFFFFFF*0xFFFFFFFF=0xFFFFFFFE00000001（u）、
/// (-2^31)*(-2^31)=0x4000000000000000、2*(-1)=-2 等を作る。
fn e2e_e56_extmul_i64_b() -> Array[Int32] {
  [
    0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x80, 0xFF,
    0xFF, 0xFF, 0xFF,
  ]
}

///|
/// E56-extadd-i16x8 の入力（i8x16 LE 16B）: [FF,FF]=255+255（u）/-1+-1（s）、
/// [80,80]=-128+-128、[00,01]、[FF,00]、[80,7F]、[FE,FE]=-2+-2、[01,02]、[0A,14]。
fn e2e_e56_extadd_i16_vec() -> Array[Int32] {
  [
    0xFF, 0xFF, 0x80, 0x80, 0x00, 0x01, 0xFF, 0x00, 0x80, 0x7F, 0xFE, 0xFE, 0x01,
    0x02, 0x0A, 0x14,
  ]
}

///|
/// E56-extadd-i32x4 の入力（i16x8 LE 16B）: [-32768,-32768] / [-1,-1] /
/// [32767,32767] / [-32768,-2]。s は -65536/-2/65534/-32770、u は
/// 32768+32768=65536、65535+65535=131070、65534、32768+65534=98302 になる。
fn e2e_e56_extadd_i32_vec() -> Array[Int32] {
  [
    0x00, 0x80, 0x00, 0x80, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0x7F, 0x00,
    0x80, 0xFE, 0xFF,
  ]
}

///|
/// E56-dot-i16x8 の入力対 1 A（i16x8 LE 16B）: -32768 / -32768 / 32767 / 32767 /
/// -1 / 2 / 1000 / -2000。B1 と組で lane 0 が (-32768)*(-32768)*2=2^32→0x80000000
/// の wrap、lane 1 が 32767^2*2=2147352578、lane 2 が -11、lane 3 が -4000000 に
/// なる。
fn e2e_e56_dot_a1() -> Array[Int32] {
  [
    0x00, 0x80, 0x00, 0x80, 0xFF, 0x7F, 0xFF, 0x7F, 0xFF, 0xFF, 0x02, 0x00, 0xE8,
    0x03, 0x30, 0xF8,
  ]
}

///|
/// E56-dot-i16x8 の入力対 1 B: -32768 / -32768 / 32767 / 32767 / 3 / -4 / -3000 /
/// 500。
fn e2e_e56_dot_b1() -> Array[Int32] {
  [
    0x00, 0x80, 0x00, 0x80, 0xFF, 0x7F, 0xFF, 0x7F, 0x03, 0x00, 0xFC, 0xFF, 0x48,
    0xF4, 0xF4, 0x01,
  ]
}

///|
/// E56-dot-i16x8 の入力対 2 A: 32767 / 32767 / -32768 / 32767 / 1 / 2 / 3 / 4。
fn e2e_e56_dot_a2() -> Array[Int32] {
  [
    0xFF, 0x7F, 0xFF, 0x7F, 0x00, 0x80, 0xFF, 0x7F, 0x01, 0x00, 0x02, 0x00, 0x03,
    0x00, 0x04, 0x00,
  ]
}

///|
/// E56-dot-i16x8 の入力対 2 B: 32767 / 32767 / 32767 / -32768 / -1 / -2 / -3 / -4。
/// A2 と組で lane 0 = 2147352578、lane 1 = -2147418112、lane 2 = -5、lane 3 = -25。
fn e2e_e56_dot_b2() -> Array[Int32] {
  [
    0xFF, 0x7F, 0xFF, 0x7F, 0xFF, 0x7F, 0x00, 0x80, 0xFF, 0xFF, 0xFE, 0xFF, 0xFD,
    0xFF, 0xFC, 0xFF,
  ]
}

///|
/// E56 のチェックサム畳み込み（i8x16）: スタック上の結果を local 0 へ保存し、
/// 全 16 lane を `i8x16.extract_lane_u`（0xFD 0x16）で取り出して
/// `acc + v * 131^(op_i*16+lane+1)` にする。
fn e2e_e56_fold_i8x16(b : Array[Int32], op_i : Int32) -> Unit {
  b.append([0x21, 0x00]) // local.set 0
  for lane = 0; lane < 16; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x16, lane]) // local.get 0; i8x16.extract_lane_u
    e2e_e53_acc_i32(b, op_i * 16 + lane)
  }
}

///|
/// E56 のチェックサム畳み込み（i16x8）: 全 8 lane を `i16x8.extract_lane_u`
/// （0xFD 0x19）で取り出して畳み込む。
fn e2e_e56_fold_i16x8(b : Array[Int32], op_i : Int32) -> Unit {
  b.append([0x21, 0x00])
  for lane = 0; lane < 8; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x19, lane])
    e2e_e53_acc_i32(b, op_i * 8 + lane)
  }
}

///|
/// E56 のチェックサム畳み込み（i32x4）: 全 4 lane を `i32x4.extract_lane`
/// （0xFD 0x1B）で取り出し、負値は `i64.extend_i32_s` で符号拡張して畳み込む。
fn e2e_e56_fold_i32x4(b : Array[Int32], op_i : Int32) -> Unit {
  b.append([0x21, 0x00])
  for lane = 0; lane < 4; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x1B, lane])
    e2e_e53_acc_i32(b, op_i * 4 + lane)
  }
}

///|
/// E56 のチェックサム畳み込み（i64x2）: 全 2 lane を `i64x2.extract_lane`
/// （0xFD 0x1D）で取り出してそのまま畳み込む。
fn e2e_e56_fold_i64x2(b : Array[Int32], op_i : Int32) -> Unit {
  b.append([0x21, 0x00])
  for lane = 0; lane < 2; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x1D, lane])
    e2e_e53_acc_i64(b, op_i * 2 + lane)
  }
}

///|
/// E56-narrow-i8x16 の body: (i16x8 A, i16x8 B) に i8x16.narrow_i16x8_s (0x65) と
/// _u (0x66) を適用し、各 16 lane の i8x16 結果を畳む（op_i は 0..1）。
fn e2e_e56_narrow_i8_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00] // i64.const 0（acc）
  let va = e2e_e56_narrow_i8_a()
  let vb = e2e_e56_narrow_i8_b()
  for i, sub in [0x65, 0x66] {
    e2e_e51_vconst(b, va)
    e2e_e51_vconst(b, vb)
    e2e_e56_op(b, sub)
    e2e_e56_fold_i8x16(b, i)
  }
  b
}

///|
/// E56-narrow-i16x8 の body: 2 組の (i32x4 A, i32x4 B) に i16x8.narrow_i32x4_s
/// (0x85) と _u (0x86) を適用し、各 8 lane の i16x8 結果を畳む（op_i は 0..3）。
fn e2e_e56_narrow_i16_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let pairs = [
    (e2e_e56_narrow_i16_a1(), e2e_e56_narrow_i16_b1()),
    (e2e_e56_narrow_i16_a2(), e2e_e56_narrow_i16_b2()),
  ]
  let mut op_i = 0
  for pair in pairs {
    let (va, vb) = pair
    for sub in [0x85, 0x86] {
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e56_op(b, sub)
      e2e_e56_fold_i16x8(b, op_i)
      op_i += 1
    }
  }
  b
}

///|
/// E56-extend-i16x8 の body: E56 の i8x16 入力に extend_{low,high}_i8x16_{s,u}
/// (0x87-0x8A) を順に適用し、各 8 lane を畳む（op_i は 0..3）。
fn e2e_e56_extend_i16_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let v = e2e_e56_extend_i16_vec()
  for i, sub in [0x87, 0x88, 0x89, 0x8A] {
    e2e_e51_vconst(b, v)
    e2e_e56_op(b, sub)
    e2e_e56_fold_i16x8(b, i)
  }
  b
}

///|
/// E56-extend-i32x4 の body: i16x8 入力に extend_{low,high}_i16x8_{s,u}
/// (0xA7-0xAA) を順に適用し、各 4 lane を畳む。
fn e2e_e56_extend_i32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let v = e2e_e56_extend_i32_vec()
  for i, sub in [0xA7, 0xA8, 0xA9, 0xAA] {
    e2e_e51_vconst(b, v)
    e2e_e56_op(b, sub)
    e2e_e56_fold_i32x4(b, i)
  }
  b
}

///|
/// E56-extend-i64x2 の body: i32x4 入力に extend_{low,high}_i32x4_{s,u}
/// (0xC7-0xCA) を順に適用し、各 2 lane を畳む。
fn e2e_e56_extend_i64_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let v = e2e_e56_extend_i64_vec()
  for i, sub in [0xC7, 0xC8, 0xC9, 0xCA] {
    e2e_e51_vconst(b, v)
    e2e_e56_op(b, sub)
    e2e_e56_fold_i64x2(b, i)
  }
  b
}

///|
/// E56-extmul-i16x8 の body: (i8x16 A, i8x16 B) に extmul_{low,high}_i8x16_{s,u}
/// (0x9C-0x9F) を順に適用し、各 8 lane を畳む。
fn e2e_e56_extmul_i16_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let va = e2e_e56_extmul_i16_a()
  let vb = e2e_e56_extmul_i16_b()
  for i, sub in [0x9C, 0x9D, 0x9E, 0x9F] {
    e2e_e51_vconst(b, va)
    e2e_e51_vconst(b, vb)
    e2e_e56_op(b, sub)
    e2e_e56_fold_i16x8(b, i)
  }
  b
}

///|
/// E56-extmul-i32x4 の body: (i16x8 A, i16x8 B) に extmul_{low,high}_i16x8_{s,u}
/// (0xBC-0xBF) を順に適用し、各 4 lane を畳む。
fn e2e_e56_extmul_i32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let va = e2e_e56_extmul_i32_a()
  let vb = e2e_e56_extmul_i32_b()
  for i, sub in [0xBC, 0xBD, 0xBE, 0xBF] {
    e2e_e51_vconst(b, va)
    e2e_e51_vconst(b, vb)
    e2e_e56_op(b, sub)
    e2e_e56_fold_i32x4(b, i)
  }
  b
}

///|
/// E56-extmul-i64x2 の body: (i32x4 A, i32x4 B) に extmul_{low,high}_i32x4_{s,u}
/// (0xDC-0xDF) を順に適用し、各 2 lane を畳む。
fn e2e_e56_extmul_i64_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let va = e2e_e56_extmul_i64_a()
  let vb = e2e_e56_extmul_i64_b()
  for i, sub in [0xDC, 0xDD, 0xDE, 0xDF] {
    e2e_e51_vconst(b, va)
    e2e_e51_vconst(b, vb)
    e2e_e56_op(b, sub)
    e2e_e56_fold_i64x2(b, i)
  }
  b
}

///|
/// E56-extadd-i16x8 の body: i8x16 入力に extadd_pairwise_i8x16_s (0x7C) と _u
/// (0x7D) を適用し、各 8 lane を畳む。
fn e2e_e56_extadd_i16_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let v = e2e_e56_extadd_i16_vec()
  for i, sub in [0x7C, 0x7D] {
    e2e_e51_vconst(b, v)
    e2e_e56_op(b, sub)
    e2e_e56_fold_i16x8(b, i)
  }
  b
}

///|
/// E56-extadd-i32x4 の body: i16x8 入力に extadd_pairwise_i16x8_s (0x7E) と _u
/// (0x7F) を適用し、各 4 lane を畳む。
fn e2e_e56_extadd_i32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let v = e2e_e56_extadd_i32_vec()
  for i, sub in [0x7E, 0x7F] {
    e2e_e51_vconst(b, v)
    e2e_e56_op(b, sub)
    e2e_e56_fold_i32x4(b, i)
  }
  b
}

///|
/// E56-dot-i16x8 の body: 2 組の (i16x8 A, i16x8 B) に i32x4.dot_i16x8_s (0xBA)
/// を適用し、各 4 lane を畳む（op_i は 0..1）。
fn e2e_e56_dot_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let pairs = [
    (e2e_e56_dot_a1(), e2e_e56_dot_b1()),
    (e2e_e56_dot_a2(), e2e_e56_dot_b2()),
  ]
  for i, pair in pairs {
    let (va, vb) = pair
    e2e_e51_vconst(b, va)
    e2e_e51_vconst(b, vb)
    e2e_e56_op(b, 0xBA)
    e2e_e56_fold_i32x4(b, i)
  }
  b
}

// ---------------------------------------------------------------------------
// SIMD S5a: f32x4 / f64x2 の浮動小数点 36 命令（splat 2・lane 4・丸め 8・
// 演算 22）を data 無しの 8 ケースで検証する（E57-*）。
//
// NaN lane の比較方針: NaN の payload（符号・ビットパターン）は engine 間で
// 差が出るため、生ビット一致を要求しない。各 lane を scalar へ取り出した後、
// `f32.ne(x, x)` / `f64.ne(x, x)` が真なら既知の canonical NaN
// （f32: 0x7FC00000、f64: 0x7FF8000000000000）へ置換し、非 NaN lane は
// 生ビットのまま i64 チェックサムへ畳み込む。これにより「NaN であること」は
// canonical NaN との一致で、非 NaN lane はビット一致で検証される。
// SIMD の float 比較（f32x4.eq 等）は S5a の対象外（S5c）なので、抽出後の
// scalar 比較で NaN 性を判定する。
// ---------------------------------------------------------------------------

///|
/// E57: S5a の 0xFD subopcode を積む（`e2e_uleb` が最小長で符号化する）。
fn e2e_e57_op(b : Array[Int32], sub : Int32) -> Unit {
  b.push(0xFD)
  b.append(e2e_uleb(sub))
}

///|
/// E57: f32x4 の 4 lane ビット（LE 順）を 16 バイトの `v128.const` ペイロードへ。
fn e2e_e57_f32x4_bytes(bits : Array[Int32]) -> Array[Int32] {
  let out : Array[Int32] = []
  for w in bits {
    out.append(e2e_le32(w))
  }
  out
}

///|
/// E57: f64x2 の 2 lane ビット（LE 順）を 16 バイトの `v128.const` ペイロードへ。
fn e2e_e57_f64x2_bytes(bits : Array[Int64]) -> Array[Int32] {
  let out : Array[Int32] = []
  for w in bits {
    out.append(e2e_le64(w))
  }
  out
}

///|
/// E57: スタック上の f32 スカラーを NaN 正規化（NaN なら 0x7FC00000、非 NaN なら
/// 生ビット）して i64 へ拡張し、重み index でチェックサムへ畳み込む。
/// local 1 は f32 として宣言済みであること。
fn e2e_e57_fold_f32_value(b : Array[Int32], index : Int32) -> Unit {
  b.append([0x21, 0x01]) // local.set 1 (f32)
  e2e_i32_const(b, 0x7FC00000) // val1: canonical NaN
  b.append([0x20, 0x01, 0xBC]) // local.get 1; i32.reinterpret_f32
  b.append([0x20, 0x01, 0x20, 0x01, 0x5C]) // f32.ne(x, x) → NaN なら 1
  b.push(0x1B) // select（NaN なら canonical、そうでなければ生ビット）
  b.push(0xAD) // i64.extend_i32_u
  e2e_e53_acc_i64(b, index)
}

///|
/// E57: スタック上の f64 スカラーを NaN 正規化（NaN なら 0x7FF8000000000000、
/// 非 NaN なら生ビット）してチェックサムへ畳み込む。local 1 は f64 として
/// 宣言済みであること。
fn e2e_e57_fold_f64_value(b : Array[Int32], index : Int32) -> Unit {
  b.append([0x21, 0x01]) // local.set 1 (f64)
  b.push(0x42) // i64.const canonical NaN
  b.append(e2e_sleb64(0x7FF8000000000000L))
  b.append([0x20, 0x01, 0xBD]) // local.get 1; i64.reinterpret_f64
  b.append([0x20, 0x01, 0x20, 0x01, 0x62]) // f64.ne(x, x) → NaN なら 1
  b.push(0x1B) // select
  e2e_e53_acc_i64(b, index)
}

///|
/// E57: スタック上の f32x4 結果を local 0（v128）へ保存し、全 4 lane を
/// `f32x4.extract_lane`（0xFD 0x1F）で取り出して NaN 正規化付きで畳み込む。
fn e2e_e57_fold_f32x4(b : Array[Int32], start_index : Int32) -> Unit {
  b.append([0x21, 0x00]) // local.set 0 (v128)
  for lane = 0; lane < 4; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x1F, lane]) // local.get 0; f32x4.extract_lane
    e2e_e57_fold_f32_value(b, start_index + lane)
  }
}

///|
/// E57: スタック上の f64x2 結果を local 0（v128）へ保存し、全 2 lane を
/// `f64x2.extract_lane`（0xFD 0x21）で取り出して NaN 正規化付きで畳み込む。
fn e2e_e57_fold_f64x2(b : Array[Int32], start_index : Int32) -> Unit {
  b.append([0x21, 0x00]) // local.set 0 (v128)
  for lane = 0; lane < 2; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x21, lane]) // local.get 0; f64x2.extract_lane
    e2e_e57_fold_f64_value(b, start_index + lane)
  }
}

///|
/// E57-splat-lane-f32x4 の body: f32x4.splat（1.5 / -0.0 / 最小 subnormal / +inf /
/// NaN payload）、f32x4.extract_lane 全 lane（1.5 / -2.25 / NaN / 最小 subnormal
/// の混在ベクタ）、extract → splat の往復、f32x4.replace_lane 全 lane
/// （base [1.5, -2.25, 3.0, -4.0] の各 lane を 10.25 / -0.5 / -0.0 / NaN で置換し、
/// 他 lane 不変を全 lane のチェックサムで確認する）。
fn e2e_e57_splat_lane_f32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00] // i64.const 0（acc）
  let mut idx = 0
  for bits in [0x3FC00000, 0x80000000, 0x00000001, 0x7F800000, 0x7FC00001] {
    e2e_f32_const(b, bits)
    e2e_e57_op(b, 0x13) // f32x4.splat
    e2e_e57_fold_f32x4(b, idx)
    idx += 4
  }
  let v_mixed = e2e_e57_f32x4_bytes([
    0x3FC00000, 0xC0100000, 0x7FC00003, 0x00000001,
  ])
  for lane = 0; lane < 4; lane = lane + 1 {
    e2e_e51_vconst(b, v_mixed)
    b.append([0xFD, 0x1F, lane]) // f32x4.extract_lane lane
    e2e_e57_fold_f32_value(b, idx)
    idx += 1
  }
  // extract_lane 1 → splat の往復（スカラー F32 が splat の入力型）。
  e2e_e51_vconst(b, v_mixed)
  b.append([0xFD, 0x1F, 0x01])
  e2e_e57_op(b, 0x13)
  e2e_e57_fold_f32x4(b, idx)
  idx += 4
  let base = e2e_e57_f32x4_bytes([
    0x3FC00000, 0xC0100000, 0x40400000, 0xC0800000,
  ]) // [1.5, -2.25, 3.0, -4.0]
  let repl = [0x41240000, 0xBF000000, 0x80000000, 0x7FC00005]
  for lane = 0; lane < 4; lane = lane + 1 {
    e2e_e51_vconst(b, base)
    e2e_f32_const(b, repl[lane])
    b.append([0xFD, 0x20, lane]) // f32x4.replace_lane lane
    e2e_e57_fold_f32x4(b, idx)
    idx += 4
  }
  b
}

///|
/// E57-splat-lane-f64x2 の body: f64x2.splat（1.5 / -0.0 / 最小 subnormal /
/// +inf / NaN payload）、f64x2.extract_lane 全 lane（混在ベクタ [1.5, NaN] と
/// [-2.25, 最小 subnormal]）、extract → splat の往復、f64x2.replace_lane
/// （base [1.5, -2.25] の lane 0/1 を 10.25 / NaN / -0.0 / 最小 subnormal で
/// 交互に置換し、他 lane 不変を確認する）。
fn e2e_e57_splat_lane_f64_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  for
    bits in [
      0x3FF8000000000000L, 0x8000000000000000L, 0x0000000000000001L, 0x7FF0000000000000L,
      0x7FF8000000000001L,
    ] {
    e2e_f64_const(b, bits)
    e2e_e57_op(b, 0x14) // f64x2.splat
    e2e_e57_fold_f64x2(b, idx)
    idx += 2
  }
  let v_mixed = e2e_e57_f64x2_bytes([0x3FF8000000000000L, 0x7FF8000000000003L]) // [1.5, NaN]
  let v_normal = e2e_e57_f64x2_bytes([0xC002000000000000L, 0x0000000000000001L]) // [-2.25, 最小 subnormal]
  for v in [v_mixed, v_normal] {
    for lane = 0; lane < 2; lane = lane + 1 {
      e2e_e51_vconst(b, v)
      b.append([0xFD, 0x21, lane]) // f64x2.extract_lane lane
      e2e_e57_fold_f64_value(b, idx)
      idx += 1
    }
  }
  e2e_e51_vconst(b, v_mixed)
  b.append([0xFD, 0x21, 0x01])
  e2e_e57_op(b, 0x14)
  e2e_e57_fold_f64x2(b, idx)
  idx += 2
  let base = e2e_e57_f64x2_bytes([0x3FF8000000000000L, 0xC002000000000000L]) // [1.5, -2.25]
  let repls = [
    0x4024800000000000L, 0x7FF8000000000005L, 0x8000000000000000L, 0x0000000000000002L,
  ] // [10.25, NaN, -0.0, 最小 subnormal の 2 倍]
  for i, bits in repls {
    let lane = i % 2
    e2e_e51_vconst(b, base)
    e2e_f64_const(b, bits)
    b.append([0xFD, 0x22, lane]) // f64x2.replace_lane lane
    e2e_e57_fold_f64x2(b, idx)
    idx += 2
  }
  b
}

///|
/// E57-arith-f32x4 の body: f32x4.abs / neg（±0・-1・+inf・-inf・最小 subnormal・
/// NaN を含む 2 ベクタ）、f32x4.sqrt（0, -0, 4, 2 / -1, +inf, -inf, 最小 subnormal）、
/// f32x4.add / sub / mul / div（通常値・±0・±inf・subnormal・NaN・0 除算・
/// overflow/underflow を含む 3 入力対）を全て NaN 正規化付きチェックサムへ畳む。
fn e2e_e57_arith_f32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let unary_vecs = [
    e2e_e57_f32x4_bytes([0x00000000, 0x80000000, 0xBF800000, 0x7F800000]), // +0, -0, -1, +inf
    e2e_e57_f32x4_bytes([0x80000001, 0x3FC00000, 0xFF800000, 0x7FC00001]), // -minSub, 1.5, -inf, NaN
  ]
  for v in unary_vecs {
    for sub in [0xE0, 0xE1] {
      // f32x4.abs / f32x4.neg
      e2e_e51_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e57_fold_f32x4(b, idx)
      idx += 4
    }
  }
  let sqrt_vecs = [
    e2e_e57_f32x4_bytes([0x00000000, 0x80000000, 0x40800000, 0x40000000]), // 0, -0, 4, 2
    e2e_e57_f32x4_bytes([0xBF800000, 0x7F800000, 0xFF800000, 0x00000001]), // -1, +inf, -inf, minSub
  ]
  for v in sqrt_vecs {
    e2e_e51_vconst(b, v)
    e2e_e57_op(b, 0xE3) // f32x4.sqrt
    e2e_e57_fold_f32x4(b, idx)
    idx += 4
  }
  let pairs = [
    (
      e2e_e57_f32x4_bytes([0x3FC00000, 0x80000000, 0x7F800000, 0x00000001]),
      e2e_e57_f32x4_bytes([0x40100000, 0x00000000, 0x3F800000, 0x40000000]),
    ), // [1.5, -0, +inf, minSub] と [2.25, +0, 1.0, 2.0]
    (
      e2e_e57_f32x4_bytes([0x7F7FFFFF, 0x3F800000, 0x00000000, 0x00000001]),
      e2e_e57_f32x4_bytes([0x7F7FFFFF, 0x00000000, 0x00000000, 0x00000001]),
    ), // [max, 1.0, 0, minSub] と [max, 0, 0, minSub]（overflow・0 除算・underflow）
    (
      e2e_e57_f32x4_bytes([0x7FC00001, 0x41200000, 0x7F800000, 0xFF800000]),
      e2e_e57_f32x4_bytes([0x3FC00000, 0x7FC00002, 0xFF800000, 0x7F800000]),
    ), // [NaN, 10.0, +inf, -inf] と [1.5, NaN, -inf, +inf]
  ]
  for pair in pairs {
    let (va, vb) = pair
    for sub in [0xE4, 0xE5, 0xE6, 0xE7] {
      // f32x4.add / sub / mul / div
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e57_op(b, sub)
      e2e_e57_fold_f32x4(b, idx)
      idx += 4
    }
  }
  b
}

///|
/// E57-arith-f64x2 の body: f64x2.abs / neg（±0・-inf・+inf・-inf・最小 subnormal・
/// NaN を含む 4 ベクタ）、f64x2.sqrt（0, -0, 4, 2, -1, +inf, -inf, 最小 subnormal）、
/// f64x2.add / sub / mul / div（通常値・±0・±inf・subnormal・NaN・0 除算・
/// overflow/underflow を含む 6 入力対）を NaN 正規化付きチェックサムへ畳む。
fn e2e_e57_arith_f64_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let unary_vecs = [
    e2e_e57_f64x2_bytes([0x0000000000000000L, 0x8000000000000000L]), // +0, -0
    e2e_e57_f64x2_bytes([0xBFF8000000000000L, 0x7FF0000000000000L]), // -1.5, +inf
    e2e_e57_f64x2_bytes([0xFFF0000000000000L, 0x8000000000000001L]), // -inf, -minSub
    e2e_e57_f64x2_bytes([0x7FF8000000000001L, 0x3FF8000000000000L]), // NaN, 1.5
  ]
  for v in unary_vecs {
    for sub in [0xEC, 0xED] {
      // f64x2.abs / f64x2.neg
      e2e_e51_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e57_fold_f64x2(b, idx)
      idx += 2
    }
  }
  let sqrt_vecs = [
    e2e_e57_f64x2_bytes([0x0000000000000000L, 0x8000000000000000L]),
    e2e_e57_f64x2_bytes([0x4010000000000000L, 0x4000000000000000L]), // 4, 2
    e2e_e57_f64x2_bytes([0xBFF0000000000000L, 0x7FF0000000000000L]), // -1, +inf
    e2e_e57_f64x2_bytes([0xFFF0000000000000L, 0x0000000000000001L]), // -inf, minSub
  ]
  for v in sqrt_vecs {
    e2e_e51_vconst(b, v)
    e2e_e57_op(b, 0xEF) // f64x2.sqrt
    e2e_e57_fold_f64x2(b, idx)
    idx += 2
  }
  let pairs = [
    (
      e2e_e57_f64x2_bytes([0x3FF8000000000000L, 0x8000000000000000L]),
      e2e_e57_f64x2_bytes([0x4002000000000000L, 0x0000000000000000L]),
    ), // [1.5, -0] と [2.25, +0]
    (
      e2e_e57_f64x2_bytes([0x7FF0000000000000L, 0x0000000000000001L]),
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0x4000000000000000L]),
    ), // [+inf, minSub] と [1.0, 2.0]
    (
      e2e_e57_f64x2_bytes([0x7FEFFFFFFFFFFFFFL, 0x0000000000000000L]),
      e2e_e57_f64x2_bytes([0x7FEFFFFFFFFFFFFFL, 0x0000000000000000L]),
    ), // [max, 0] と [max, 0]（overflow・0 除算）
    (
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0xBFF0000000000000L]),
      e2e_e57_f64x2_bytes([0x0000000000000000L, 0x7FF0000000000000L]),
    ), // [1.0, -1.0] と [0, +inf]
    (
      e2e_e57_f64x2_bytes([0x7FF8000000000001L, 0x4024000000000000L]),
      e2e_e57_f64x2_bytes([0x3FF8000000000000L, 0x7FF8000000000002L]),
    ), // [NaN, 10.0] と [1.5, NaN]
    (
      e2e_e57_f64x2_bytes([0x0000000000000001L, 0xFFF0000000000000L]),
      e2e_e57_f64x2_bytes([0x0000000000000001L, 0xFFF0000000000000L]),
    ), // [minSub, -inf] と [minSub, -inf]（subnormal 演算・-inf 同士）
  ]
  for pair in pairs {
    let (va, vb) = pair
    for sub in [0xF0, 0xF1, 0xF2, 0xF3] {
      // f64x2.add / sub / mul / div
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e57_op(b, sub)
      e2e_e57_fold_f64x2(b, idx)
      idx += 2
    }
  }
  b
}

///|
/// E57-minmax-f32x4 の body: f32x4.min / max / pmin / pmax を 3 入力対へ適用する。
/// (1) [NaN, 1.0, -0, +0] と [1.0, NaN, +0, -0]（NaN 伝播の差・pmin/pmax の
/// 引数順依存・±0 の規則差）、(2) 通常値（2/-2/0.5/-0.5 と 1/1/0.25/-0.25）、
/// (3) ±inf と NaN 同士・等値。
fn e2e_e57_minmax_f32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let pairs = [
    (
      e2e_e57_f32x4_bytes([0x7FC00001, 0x3F800000, 0x80000000, 0x00000000]),
      e2e_e57_f32x4_bytes([0x3F800000, 0x7FC00002, 0x00000000, 0x80000000]),
    ),
    (
      e2e_e57_f32x4_bytes([0x40000000, 0xC0000000, 0x3F000000, 0xBF000000]),
      e2e_e57_f32x4_bytes([0x3F800000, 0x3F800000, 0x3E800000, 0xBE800000]),
    ),
    (
      e2e_e57_f32x4_bytes([0x7F800000, 0xFF800000, 0x7FC00003, 0x40400000]),
      e2e_e57_f32x4_bytes([0x3F800000, 0x3F800000, 0x7FC00004, 0x40400000]),
    ),
  ]
  for pair in pairs {
    let (va, vb) = pair
    for sub in [0xE8, 0xE9, 0xEA, 0xEB] {
      // f32x4.min / max / pmin / pmax
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e57_op(b, sub)
      e2e_e57_fold_f32x4(b, idx)
      idx += 4
    }
  }
  b
}

///|
/// E57-minmax-f64x2 の body: f64x2.min / max / pmin / pmax を 4 入力対へ適用する。
/// (1) [NaN, 1.0] と [1.0, NaN]（pmin(NaN,1) と pmin(1,NaN) の差）、
/// (2) [-0, +0] と [+0, -0]（pmin/pmax と min/max の ±0 差）、
/// (3) 通常値、(4) ±inf。すべて全 lane をチェックサムへ畳む。
fn e2e_e57_minmax_f64_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let pairs = [
    (
      e2e_e57_f64x2_bytes([0x7FF8000000000001L, 0x3FF0000000000000L]),
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0x7FF8000000000002L]),
    ),
    (
      e2e_e57_f64x2_bytes([0x8000000000000000L, 0x0000000000000000L]),
      e2e_e57_f64x2_bytes([0x0000000000000000L, 0x8000000000000000L]),
    ),
    (
      e2e_e57_f64x2_bytes([0x4000000000000000L, 0xC000000000000000L]),
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0x3FF0000000000000L]),
    ),
    (
      e2e_e57_f64x2_bytes([0x7FF0000000000000L, 0xFFF0000000000000L]),
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0x3FF0000000000000L]),
    ),
  ]
  for pair in pairs {
    let (va, vb) = pair
    for sub in [0xF4, 0xF5, 0xF6, 0xF7] {
      // f64x2.min / max / pmin / pmax
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e57_op(b, sub)
      e2e_e57_fold_f64x2(b, idx)
      idx += 2
    }
  }
  b
}

///|
/// E57-rounding-f32x4 の body: f32x4.ceil / floor / trunc / nearest を 5 ベクタへ
/// 適用する。0.5/1.5/2.5/-0.5（nearest の ties-to-even）、-1.5/-2.5/±0、
/// 1.9999999/-1.9999999/0.49999997/-0.49999997、±inf/NaN/16777215.0（整数境界）、
/// ±16777216.0/±1.0（2^24 境界と整数値）を含む。
fn e2e_e57_rounding_f32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let vecs = [
    e2e_e57_f32x4_bytes([0x3F000000, 0x3FC00000, 0x40200000, 0xBF000000]), // 0.5, 1.5, 2.5, -0.5
    e2e_e57_f32x4_bytes([0xBFC00000, 0xC0200000, 0x00000000, 0x80000000]), // -1.5, -2.5, +0, -0
    e2e_e57_f32x4_bytes([0x3FFFFFFF, 0xBFFFFFFF, 0x3EFFFFFF, 0xBEFFFFFF]), // 1.9999999, -1.9999999, 0.49999997, -0.49999997
    e2e_e57_f32x4_bytes([0x7F800000, 0xFF800000, 0x7FC00001, 0x4B7FFFFF]), // +inf, -inf, NaN, 16777215.0
    e2e_e57_f32x4_bytes([0x4B800000, 0xCB800000, 0x3F800000, 0xBF800000]), // 16777216.0, -16777216.0, 1.0, -1.0
  ]
  for v in vecs {
    for sub in [0x67, 0x68, 0x69, 0x6A] {
      // f32x4.ceil / floor / trunc / nearest
      e2e_e51_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e57_fold_f32x4(b, idx)
      idx += 4
    }
  }
  b
}

///|
/// E57-rounding-f64x2 の body: f64x2.ceil / floor / trunc / nearest を 9 ベクタへ
/// 適用する。0.5/1.5、2.5/-0.5、-1.5/-2.5、±0、1.9999999999999998 /
/// -1.9999999999999998、0.49999999999999994 / -0.49999999999999994、
/// ±inf、NaN / 2^52、±1.0 を含む。
fn e2e_e57_rounding_f64_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let vecs = [
    e2e_e57_f64x2_bytes([0x3FE0000000000000L, 0x3FF8000000000000L]), // 0.5, 1.5
    e2e_e57_f64x2_bytes([0x4004000000000000L, 0xBFE0000000000000L]), // 2.5, -0.5
    e2e_e57_f64x2_bytes([0xBFF8000000000000L, 0xC004000000000000L]), // -1.5, -2.5
    e2e_e57_f64x2_bytes([0x0000000000000000L, 0x8000000000000000L]), // +0, -0
    e2e_e57_f64x2_bytes([0x3FFFFFFFFFFFFFFFL, 0xBFFFFFFFFFFFFFFFL]), // 1.999... , -1.999...
    e2e_e57_f64x2_bytes([0x3FDFFFFFFFFFFFFFL, 0xBFDFFFFFFFFFFFFFL]), // 0.4999..., -0.4999...
    e2e_e57_f64x2_bytes([0x7FF0000000000000L, 0xFFF0000000000000L]), // +inf, -inf
    e2e_e57_f64x2_bytes([0x7FF8000000000001L, 0x4330000000000000L]), // NaN, 2^52
    e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0xBFF0000000000000L]), // 1.0, -1.0
  ]
  for v in vecs {
    for sub in [0x74, 0x75, 0x7A, 0x94] {
      // f64x2.ceil / floor / trunc / nearest
      e2e_e51_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e57_fold_f64x2(b, idx)
      idx += 2
    }
  }
  b
}

// ---------------------------------------------------------------------------
// SIMD S5b: 浮動小数点比較 12 命令・変換 10 命令を data 無しの 8 ケースで
// 検証する（E58-*）。
//
// 比較結果は V128 の lane マスク（真なら全ビット 1、偽なら 0）。4 本の i32 lane
// を i32x4.extract_lane で取り出し、i64.extend_i32_u でゼロ拡張してから重み付き
// i64 チェックサムへ畳む（i32x4 に unsigned extract は無いため、32 bit 全域を
// 0x00000000FFFFFFFF 対 0 として比較する）。NaN を含む lane は eq/lt/gt/le/ge
// が偽・ne のみ真、-0 と +0 は eq/le/ge が真、大小は IEEE 754 の順序で検証する。
// 変換結果の浮動小数点 lane は E57 と同じく NaN 正規化付き（f32.ne / f64.ne で
// NaN 性を検査して canonical NaN へ置換し、非 NaN は生ビット）で畳む。
// i32x4.trunc_sat_* や _zero の上位ゼロ lane は、全 4 lane を 0 込みで
// チェックサムへ畳むことで「非ゼロなら不一致」になる。
// ---------------------------------------------------------------------------

///|
/// E58: スタック上の v128（比較マスク・i32x4 変換結果）を local 0 へ保存し、
/// i32x4 lane 0..3 を `i32x4.extract_lane` で取り出して `i64.extend_i32_u`
/// （0xAD）でゼロ拡張し、演算番号と lane の通し番号の重み付きチェックサムへ
/// 畳み込む。0xFFFFFFFF と 0 を含む全 32 bit をそのまま比較する。
fn e2e_e58_fold_i32x4_u(b : Array[Int32], start_index : Int32) -> Unit {
  b.append([0x21, 0x00]) // local.set 0 (v128)
  for lane = 0; lane < 4; lane = lane + 1 {
    b.append([0x20, 0x00, 0xFD, 0x1B, lane]) // i32x4.extract_lane lane
    b.push(0xAD) // i64.extend_i32_u（0xFFFFFFFF を 0x00000000FFFFFFFF に）
    e2e_e53_acc_i64(b, start_index + lane)
  }
}

///|
/// E58: i32x4 の 4 lane（LE 順）を 16 バイトの `v128.const` ペイロードへ。
fn e2e_e58_i32x4_bytes(bits : Array[Int32]) -> Array[Int32] {
  let out : Array[Int32] = []
  for w in bits {
    out.append(e2e_le32(w))
  }
  out
}

///|
/// E58 の trunc_sat 用: スタックへ 16 バイトのベクタを積む。値は `bytes` の
/// まま（引数 0 の i32 を `i32x4.splat` して `v128.xor` で混ぜるので実行時値
/// になる）。通常の定数 `v128.const` のまま同じ関数から
/// `i32x4.trunc_sat_*` を複数回呼ぶと、MoonBit native --release の
/// `@simd.i32x4_trunc_sat_*` 定数伝播バグ（別記
/// `.local/toolchain-issues/moonbit-native-release-trunc-sat.md`）で 2 回目以降の
/// 飽和変換が誤値（0x80000000）になる。それを回避するための実行時値化で、
/// wasm2moon の lowering 意味論は不変（引数は常に 0、データ不要・trap なし）。
fn e2e_e58_opaque_vconst(b : Array[Int32], bytes : Array[Int32]) -> Unit {
  b.append([0x20, 0x00]) // local.get 0（i32 param = 0）
  b.append([0xFD, 0x11]) // i32x4.splat
  b.append([0xFD, 0x0C]) // v128.const
  b.append(bytes)
  b.append([0xFD, 0x51]) // v128.xor（0 を混ぜるので値は bytes のまま）
}

///|
/// E58 の trunc_sat 用 fold: スタック上の v128（比較マスク・i32x4 変換結果）を
/// local 1（i32 param が local 0 のため）へ保存し、i32x4 lane 0..3 を
/// `i32x4.extract_lane` で取り出して `i64.extend_i32_u` でゼロ拡張し、
/// 重み付きチェックサムへ畳み込む。
fn e2e_e58_fold_i32x4_u_l1(b : Array[Int32], start_index : Int32) -> Unit {
  b.append([0x21, 0x01]) // local.set 1 (v128)
  for lane = 0; lane < 4; lane = lane + 1 {
    b.append([0x20, 0x01, 0xFD, 0x1B, lane]) // i32x4.extract_lane lane
    b.push(0xAD) // i64.extend_i32_u
    e2e_e53_acc_i64(b, start_index + lane)
  }
}

///|
/// E58-cmp-f32x4 の body: f32x4 の比較 6 命令（0x41-0x46）を 4 入力対へ適用する。
/// (1) [NaN, +0, 1.0, -2.0] と [NaN, -0, 1.0, 2.5]（NaN 同士・±0・等値・大小）、
/// (2) [NaN, 5.0, -1.5, +inf] と [1.0, NaN, -1.5, +inf]（NaN 対有限・等値・+inf 同士）、
/// (3) [3.5, -3.5, +0, +inf] と [2.5, -2.5, -0, max]（大小・±0・+inf 対 max）、
/// (4) [minSub, -minSub, max, -inf] と [+0, minSub, max, -max]
/// （subnormal の大小・max 等値・-inf 対 -max）。各マスクの 4 lane を畳む。
fn e2e_e58_cmp_f32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00] // i64.const 0（acc）
  let mut idx = 0
  let pairs = [
    (
      e2e_e57_f32x4_bytes([0x7FC00001, 0x00000000, 0x3F800000, 0xC0000000]),
      e2e_e57_f32x4_bytes([0x7FC00002, 0x80000000, 0x3F800000, 0x40200000]),
    ),
    (
      e2e_e57_f32x4_bytes([0x7FC00003, 0x40A00000, 0xBFC00000, 0x7F800000]),
      e2e_e57_f32x4_bytes([0x3F800000, 0x7FC00004, 0xBFC00000, 0x7F800000]),
    ),
    (
      e2e_e57_f32x4_bytes([0x40600000, 0xC0600000, 0x00000000, 0x7F800000]),
      e2e_e57_f32x4_bytes([0x40200000, 0xC0200000, 0x80000000, 0x7F7FFFFF]),
    ),
    (
      e2e_e57_f32x4_bytes([0x00000001, 0x80000001, 0x7F7FFFFF, 0xFF800000]),
      e2e_e57_f32x4_bytes([0x00000000, 0x00000001, 0x7F7FFFFF, 0xFF7FFFFF]),
    ),
  ]
  for pair in pairs {
    let (va, vb) = pair
    for op_i = 0; op_i < 6; op_i = op_i + 1 {
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e57_op(b, 0x41 + op_i) // f32x4.eq / ne / lt / gt / le / ge
      e2e_e58_fold_i32x4_u(b, idx)
      idx += 4
    }
  }
  b
}

///|
/// E58-cmp-f64x2 の body: f64x2 の比較 6 命令（0x47-0x4C）を 7 入力対へ適用する。
/// (1) [NaN, +0] と [NaN, -0]、(2) [NaN, 1.0] と [1.0, NaN]、
/// (3) [-1.0, 2.0] と [+0, 2.0]、(4) [+inf, 3.5] と [max, -3.5]、
/// (5) [-inf, minSub] と [-max, +0]、(6) [-minSub, -2.0] と [minSub, 2.5]、
/// (7) [+0, -0] と [-0, +0]（±0 の両方向）。各マスクの 4 本の i32 lane を畳む。
fn e2e_e58_cmp_f64_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let pairs = [
    (
      e2e_e57_f64x2_bytes([0x7FF8000000000001L, 0x0000000000000000L]),
      e2e_e57_f64x2_bytes([0x7FF8000000000002L, 0x8000000000000000L]),
    ),
    (
      e2e_e57_f64x2_bytes([0x7FF8000000000003L, 0x3FF0000000000000L]),
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0x7FF8000000000004L]),
    ),
    (
      e2e_e57_f64x2_bytes([0xBFF0000000000000L, 0x4000000000000000L]),
      e2e_e57_f64x2_bytes([0x0000000000000000L, 0x4000000000000000L]),
    ),
    (
      e2e_e57_f64x2_bytes([0x7FF0000000000000L, 0x400C000000000000L]),
      e2e_e57_f64x2_bytes([0x7FEFFFFFFFFFFFFFL, 0xC00C000000000000L]),
    ),
    (
      e2e_e57_f64x2_bytes([0xFFF0000000000000L, 0x0000000000000001L]),
      e2e_e57_f64x2_bytes([0xFFEFFFFFFFFFFFFFL, 0x0000000000000000L]),
    ),
    (
      e2e_e57_f64x2_bytes([0x8000000000000001L, 0xC000000000000000L]),
      e2e_e57_f64x2_bytes([0x0000000000000001L, 0x4004000000000000L]),
    ),
    (
      e2e_e57_f64x2_bytes([0x0000000000000000L, 0x8000000000000000L]),
      e2e_e57_f64x2_bytes([0x8000000000000000L, 0x0000000000000000L]),
    ),
  ]
  for pair in pairs {
    let (va, vb) = pair
    for op_i = 0; op_i < 6; op_i = op_i + 1 {
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e57_op(b, 0x47 + op_i) // f64x2.eq / ne / lt / gt / le / ge
      e2e_e58_fold_i32x4_u(b, idx)
      idx += 4
    }
  }
  b
}

///|
/// E58-demote-f64x2 の body: f32x4.demote_f64x2_zero（0x5E）を 10 入力へ適用し、
/// 上位 2 lane を含む 4 lane を NaN 正規化付きで畳む。(1) 通常値 [1.5, -2.25]、
/// (2) ±0、(3) ±最小 f64 subnormal（f32 では ±0 へ丸め）、(4) 2^-149 と 2^-150
/// （f32 最小 subnormal と half-ulp ties-to-even → 0）、(5) ±1.5*2^-149（ties で
/// f32 subnormal 2/0x80000002 へ）、(6) 1+2^-24 と 1+3*2^-24（ties-to-even で
/// 1.0 と 1+2^-22）、(7) ±inf、(8) f32 max 相当の f64 と f32 max/2^128 の中点
/// （max 維持と +inf への丸め）、(9) ±2^128（±inf）、(10) ±NaN payload。
fn e2e_e58_demote_f64_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let vecs = [
    e2e_e57_f64x2_bytes([0x3FF8000000000000L, 0xC002000000000000L]),
    e2e_e57_f64x2_bytes([0x0000000000000000L, 0x8000000000000000L]),
    e2e_e57_f64x2_bytes([0x0000000000000001L, 0x8000000000000001L]),
    e2e_e57_f64x2_bytes([0x36A0000000000000L, 0x3690000000000000L]),
    e2e_e57_f64x2_bytes([0x36A8000000000000L, 0xB6A8000000000000L]),
    e2e_e57_f64x2_bytes([0x3FF0000010000000L, 0x3FF0000030000000L]),
    e2e_e57_f64x2_bytes([0x7FF0000000000000L, 0xFFF0000000000000L]),
    e2e_e57_f64x2_bytes([0x47EFFFFFE0000000L, 0x47EFFFFFF0000000L]),
    e2e_e57_f64x2_bytes([0x47F0000000000000L, 0xC7F0000000000000L]),
    e2e_e57_f64x2_bytes([0x7FF8000000000001L, 0xFFF8000000000003L]),
  ]
  for v in vecs {
    e2e_e51_vconst(b, v)
    e2e_e57_op(b, 0x5E) // f32x4.demote_f64x2_zero
    e2e_e57_fold_f32x4(b, idx)
    idx += 4
  }
  b
}

///|
/// E58-promote-f32x4 の body: f64x2.promote_low_f32x4（0x5F）を 8 入力へ適用し、
/// 下位 2 lane の f64 結果を NaN 正規化付きで畳む。(1)(2) 通常値 [1.5, -2.25] と
/// 上位 lane だけが異なる入力（上位 2 lane が無視されること）、(3) ±0、
/// (4) ±inf、(5) f32 最小/最大 subnormal、(6) -最小 subnormal と最小 normal、
/// (7) ±NaN payload、(8) ±f32 max。subnormal は f64 の normal へ正確に拡張される。
fn e2e_e58_promote_f32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let vecs = [
    e2e_e57_f32x4_bytes([0x3FC00000, 0xC0100000, 0x40400000, 0x40800000]),
    e2e_e57_f32x4_bytes([0x3FC00000, 0xC0100000, 0x80000000, 0x7F800000]),
    e2e_e57_f32x4_bytes([0x00000000, 0x80000000, 0x3F800000, 0xBF800000]),
    e2e_e57_f32x4_bytes([0x7F800000, 0xFF800000, 0x00000000, 0x00000000]),
    e2e_e57_f32x4_bytes([0x00000001, 0x007FFFFF, 0x3F800000, 0x40000000]),
    e2e_e57_f32x4_bytes([0x80000001, 0x00800000, 0x3F800000, 0x40000000]),
    e2e_e57_f32x4_bytes([0x7FC00001, 0xFFC00003, 0x3F800000, 0x40000000]),
    e2e_e57_f32x4_bytes([0x7F7FFFFF, 0xFF7FFFFF, 0x3F800000, 0x40000000]),
  ]
  for v in vecs {
    e2e_e51_vconst(b, v)
    e2e_e57_op(b, 0x5F) // f64x2.promote_low_f32x4
    e2e_e57_fold_f64x2(b, idx)
    idx += 2
  }
  b
}

///|
/// E58-convert-f32x4 の body: f32x4.convert_i32x4_s（0xFA）と convert_i32x4_u
/// （0xFB）を 4 入力へ適用し、4 lane を NaN 正規化付きで畳む（結果は有限）。
/// (1) INT_MIN / INT_MAX / -1 / 0、(2) 1 / 2^24+1（ties-to-even で 2^24）/
/// 2^24+3（ties-to-even で 2^24+4）/ 2^24+2（厳密）、(3) 2^31-64（ties-to-even で
/// 2^31）/ 2^31-65（2^31-128）/ 2^32-128（u の ties-to-even で 2^32）/
/// 2^32-129（u で 2^32-256）、(4) 0x80000001 / 0x00FFFFFF / -16777216 /
/// 2^32-256。signed は INT_MAX が 2^31 へ、unsigned は 0xFFFFFFFF が 2^32 へ丸まる。
fn e2e_e58_convert_f32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let vecs = [
    e2e_e58_i32x4_bytes([0x80000000, 0x7FFFFFFF, 0xFFFFFFFF, 0x00000000]),
    e2e_e58_i32x4_bytes([0x00000001, 0x01000001, 0x01000003, 0x01000002]),
    e2e_e58_i32x4_bytes([0x7FFFFFC0, 0x7FFFFFBF, 0xFFFFFF80, 0xFFFFFF7F]),
    e2e_e58_i32x4_bytes([0x80000001, 0x00FFFFFF, 0xFF000000, 0xFFFFFF00]),
  ]
  for v in vecs {
    for sub in [0xFA, 0xFB] {
      // f32x4.convert_i32x4_s / f32x4.convert_i32x4_u
      e2e_e51_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e57_fold_f32x4(b, idx)
      idx += 4
    }
  }
  b
}

///|
/// E58-convert-f64x2 の body: f64x2.convert_low_i32x4_s（0xFE）と _u（0xFF）を
/// 4 入力へ適用し、下位 2 lane の f64 結果を畳む。上位 2 lane の i32 は無視される
/// ことを、(1)(2) 同じ下位 2 lane で上位 2 lane だけが異なる入力対で固定する。
/// (3) -1 / 0、(4) -1 / 1 の下位と異なる上位 lane。INT_MIN/INT_MAX は f64 で正確。
fn e2e_e58_convert_f64_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let vecs = [
    e2e_e58_i32x4_bytes([0x80000000, 0x7FFFFFFF, 0x11111111, 0x22222222]),
    e2e_e58_i32x4_bytes([0x80000000, 0x7FFFFFFF, 0xFFFFFFFF, 0x00000000]),
    e2e_e58_i32x4_bytes([0xFFFFFFFF, 0x00000000, 0x7FFFFFFF, 0x80000000]),
    e2e_e58_i32x4_bytes([0xFFFFFFFF, 0x00000001, 0x33333333, 0x44444444]),
  ]
  for v in vecs {
    for sub in [0xFE, 0xFF] {
      // f64x2.convert_low_i32x4_s / f64x2.convert_low_i32x4_u
      e2e_e51_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e57_fold_f64x2(b, idx)
      idx += 2
    }
  }
  b
}

///|
/// E58-trunc-sat-f32x4 の body: i32x4.trunc_sat_f32x4_s（0xF8）と _u（0xF9）を
/// 6 入力へ適用し、4 lane を i64.extend_i32_u 付きで畳む。params は [i32]（常に 0）
/// で、入力ベクタは `e2e_e58_opaque_vconst` により実行時値化する（native
/// --release の定数 trunc_sat 誤最適化を避けるため。コメント参照）。
/// (1) NaN → 0、+inf → s 最大 / u 最大、-inf → s 最小 / u 0、+0、
/// (2) -0 / 0.5 / -0.5 / 1.9（小数の切り捨てと負値の u → 0）、
/// (3) -1.9 / 3.7 / -3.7 / 2.5、(4) -2.5 / 2^31 / -2^31 / 2^32
/// （範囲外有限値の飽和）、(5) -1.0 / ±f32 max / 1.5（極端な範囲外の飽和）、
/// (6) 2^31-128 / -2^31 / 2^32-256 / 2^32（境界直前と直前の飽和）。
fn e2e_e58_trunc_sat_f32_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let vecs = [
    e2e_e57_f32x4_bytes([0x7FC00001, 0x7F800000, 0xFF800000, 0x00000000]),
    e2e_e57_f32x4_bytes([0x80000000, 0x3F000000, 0xBF000000, 0x3FF33333]),
    e2e_e57_f32x4_bytes([0xBFF33333, 0x406CCCCD, 0xC06CCCCD, 0x40200000]),
    e2e_e57_f32x4_bytes([0xC0200000, 0x4F000000, 0xCF000000, 0x4F800000]),
    e2e_e57_f32x4_bytes([0xBF800000, 0x7F7FFFFF, 0xFF7FFFFF, 0x3FC00000]),
    e2e_e57_f32x4_bytes([0x4EFFFFFF, 0xCF000000, 0x4F7FFFFF, 0x4F800000]),
  ]
  for v in vecs {
    for sub in [0xF8, 0xF9] {
      // i32x4.trunc_sat_f32x4_s / i32x4.trunc_sat_f32x4_u
      e2e_e58_opaque_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e58_fold_i32x4_u_l1(b, idx)
      idx += 4
    }
  }
  b
}

///|
/// E58-trunc-sat-f64x2 の body: i32x4.trunc_sat_f64x2_s_zero（0xFC）と _u_zero
/// （0xFD）を 10 入力へ適用し、上位 2 lane のゼロを含む 4 lane を畳む。params は
/// [i32]（常に 0）で、入力ベクタは `e2e_e58_opaque_vconst` で実行時値化する
/// （native --release の定数 trunc_sat 誤最適化を避けるため。コメント参照）。
/// (1) NaN → 0 / +inf、(2) -inf / +0、(3) -0 / 1.9、(4) -1.9 / 2.9、
/// (5) -2.9 / 0.5、(6) -0.5 / 2147483647.5（u の上限内）、
/// (7) 2^31 / 4294967295.5（u の上限、s は飽和）、(8) 2^32 / 1e30、
/// (9) -2^31-1 / -1e30、(10) ±max f64。上限外は飽和し、上位 2 lane は 0。
fn e2e_e58_trunc_sat_f64_body() -> Array[Int32] {
  let b : Array[Int32] = [0x42, 0x00]
  let mut idx = 0
  let vecs = [
    e2e_e57_f64x2_bytes([0x7FF8000000000001L, 0x7FF0000000000000L]),
    e2e_e57_f64x2_bytes([0xFFF0000000000000L, 0x0000000000000000L]),
    e2e_e57_f64x2_bytes([0x8000000000000000L, 0x3FFE666666666666L]),
    e2e_e57_f64x2_bytes([0xBFFE666666666666L, 0x4007333333333333L]),
    e2e_e57_f64x2_bytes([0xC007333333333333L, 0x3FE0000000000000L]),
    e2e_e57_f64x2_bytes([0xBFE0000000000000L, 0x41DFFFFFFFE00000L]),
    e2e_e57_f64x2_bytes([0x41E0000000000000L, 0x41EFFFFFFFF00000L]),
    e2e_e57_f64x2_bytes([0x41F0000000000000L, 0x46293E5939A08CEAL]),
    e2e_e57_f64x2_bytes([0xC1E0000000200000L, 0xC6293E5939A08CEAL]),
    e2e_e57_f64x2_bytes([0x7FEFFFFFFFFFFFFFL, 0xFFEFFFFFFFFFFFFFL]),
  ]
  for v in vecs {
    for sub in [0xFC, 0xFD] {
      // i32x4.trunc_sat_f64x2_s_zero / i32x4.trunc_sat_f64x2_u_zero
      e2e_e58_opaque_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e58_fold_i32x4_u_l1(b, idx)
      idx += 4
    }
  }
  b
}

///|
/// Phase 7-global: v128 チェックサム畳み込み（E59）。ローカル 0 = i64 acc、
/// ローカル 1 = v128 vec。スタック上の v128 を local 1 へ保存し、4 lane を
/// `acc = acc * 131 + lane`（i64.extend_i32_u）で順に畳み込む。lane の順序と
/// 値に依存するため、set/get の順序や DCE 漏れが最終値に現れる。
fn e2e_e59_fold_v128(b : Array[Int32]) -> Unit {
  b.append([0x21, 0x01]) // local.set 1 (v128)
  for lane in [0, 1, 2, 3] {
    b.append([0x20, 0x00, 0x42]) // local.get 0; i64.const 131
    b.append(e2e_sleb64(131L))
    b.append([0x7E]) // i64.mul
    b.append([0x20, 0x01, 0xFD, 0x1B, lane, 0xAD, 0x7C, 0x21, 0x00])
    // local.get 1; i32x4.extract_lane lane; i64.extend_i32_u; i64.add; local.set 0
  }
}

///|
/// E59: `v128.const` を積む（0xFD 0x0C + 16 バイト LE）。
fn e2e_e59_vconst(b : Array[Int32], lanes : Array[Int32]) -> Unit {
  b.append([0xFD, 0x0C])
  for lane in lanes {
    b.append(e2e_le32(lane))
  }
}

///|
/// E59-scalar-const-get: i32/i64/f32/f64 global の const 初期化を get し、
/// 順序依存の i64 チェックサムへ畳む。f32/f64 は trunc で整数化して混ぜる
/// （1.5 → 1、-2.5 → -2）。
fn e2e_e59_scalar_const_get_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // acc = global.get 0 (i32 → i64.extend_i32_s)
  b.append([0x23, 0x00, 0xAC])
  b.append([0x42])
  b.append(e2e_sleb64(131L))
  b.push(0x7E) // i64.mul
  b.append([0x23, 0x01, 0x7C]) // global.get 1 (i64); i64.add
  b.append([0x42])
  b.append(e2e_sleb64(131L))
  b.push(0x7E)
  b.append([0x23, 0x02, 0xAE, 0x7C]) // global.get 2 (f32); i64.trunc_f32_s; i64.add
  b.append([0x42])
  b.append(e2e_sleb64(131L))
  b.push(0x7E)
  b.append([0x23, 0x03, 0xB0, 0x7C]) // global.get 3 (f64); i64.trunc_f64_s; i64.add
  b
}

///|
/// E59-scalar-set-order: mutable global の set→get、set/get/set 順序、
/// 未使用 `global.get`（g4）を含む。i32/i64/f32/f64 すべてを更新して読む。
fn e2e_e59_scalar_set_order_body() -> Array[Int32] {
  let b : Array[Int32] = [0x23, 0x04, 0x1A] // global.get 4; drop（未使用 get）
  b.append([0x23, 0x00, 0x41, 0x05, 0x6A, 0x24, 0x00]) // g0 += 5 (10 → 15)
  b.append([0x23, 0x00, 0x41, 0x02, 0x6C, 0xAC]) // acc = g0 * 2 = 30
  b.append([0x23, 0x01, 0x42, 0x04, 0x7C, 0x24, 0x01]) // g1 += 4 (-3 → 1)
  b.append([0x23, 0x01, 0x7C]) // acc += g1 = 31
  b.append([0x23, 0x00, 0x41, 0x07, 0x6A, 0x24, 0x00]) // g0 = 22
  b.append([0x23, 0x00, 0x41, 0x03, 0x6B, 0x24, 0x00]) // g0 = 19（set/get/set）
  b.append([0x23, 0x00, 0xAC, 0x7C]) // acc += 19 = 50
  b.append([0x23, 0x02]) // g2 (f32)
  e2e_f32_const(b, 0x40000000) // 2.0
  b.append([0x92, 0x24, 0x02]) // f32.add; global.set 2（1.5 → 3.5）
  b.append([0x23, 0x02, 0xAE, 0x7C]) // acc += trunc(3.5) = 53
  b.append([0x23, 0x03]) // g3 (f64)
  e2e_f64_const(b, 0x4014000000000000L) // 5.0
  b.append([0xA0, 0x24, 0x03]) // f64.add; global.set 3（-2.5 → 2.5）
  b.append([0x23, 0x03, 0xB0, 0x7C]) // acc += trunc(2.5) = 55
  b
}

///|
/// E59-scalar-bits: f32/f64 global の NaN payload・-0.0 をビットのまま get し、
/// mutable global へ f32/f64 定数（NaN payload・最小 subnormal）を set→get する。
fn e2e_e59_scalar_bits_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.append([0x23, 0x00, 0xBC, 0xAD]) // g0 (f32) → i32.reinterpret_f32 → i64.extend_i32_u
  b.append([0x42])
  b.append(e2e_sleb64(131L))
  b.push(0x7E)
  b.append([0x23, 0x01, 0xBD, 0x7C]) // g1 (f64) → i64.reinterpret_f64; add
  b.append([0x42])
  b.append(e2e_sleb64(131L))
  b.push(0x7E)
  b.append([0x23, 0x02, 0xBC, 0xAD, 0x7C]) // g2 (-0.0f) bits; add
  b.append([0x42])
  b.append(e2e_sleb64(131L))
  b.push(0x7E)
  b.append([0x23, 0x03, 0xBD, 0x7C]) // g3 (-0.0d) bits; add
  b.append([0x42])
  b.append(e2e_sleb64(131L))
  b.push(0x7E)
  e2e_f32_const(b, 0x7FC00123) // NaN payload
  b.append([0x24, 0x02]) // global.set 2
  b.append([0x23, 0x02, 0xBC, 0xAD, 0x7C]) // set→get でビット一致を確認
  b.append([0x42])
  b.append(e2e_sleb64(131L))
  b.push(0x7E)
  e2e_f64_const(b, 1L) // 最小 subnormal
  b.append([0x24, 0x01]) // global.set 1
  b.append([0x23, 0x01, 0xBD, 0x7C]) // set→get
  b
}

///|
/// E59-v128-get-simd: v128.const で初期化した mutable/immutable global を
/// get し、i32x4.add → i32x4.mul の SIMD 演算結果をチェックサムへ畳む。
fn e2e_e59_v128_get_simd_body() -> Array[Int32] {
  let b : Array[Int32] = [
    0x23, 0x00, 0x23, 0x01, 0xFD, 0xAE, 0x01, // g0 + g1 (i32x4.add)
     0x23, 0x02, 0xFD, 0xB5, 0x01, // * g2 (i32x4.mul)
  ]
  e2e_e59_fold_v128(b)
  b.append([0x20, 0x00]) // local.get 0
  b
}

///|
/// E59-v128-set-roundtrip: global.set → global.get の roundtrip。
/// g0 = g0 + g1; g1 = g0 xor g2; g0 = g0 + g1; その g0 を読んで畳む。
fn e2e_e59_v128_set_roundtrip_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.append([0x23, 0x00, 0x23, 0x01, 0xFD, 0xAE, 0x01, 0x24, 0x00])
  b.append([0x23, 0x00, 0x23, 0x02, 0xFD, 0x51, 0x24, 0x01])
  b.append([0x23, 0x00, 0x23, 0x01, 0xFD, 0xAE, 0x01, 0x24, 0x00])
  b.append([0x23, 0x00])
  e2e_e59_fold_v128(b)
  b.append([0x20, 0x00])
  b
}

///|
/// E59-v128-dce-order: 未使用の immutable v128 global get（g1）を drop し、
/// g0 へ 2 回 set（9 → 8）してから get する。未使用 get の DCE と set 順序を
/// 生成コードで確認する。
fn e2e_e59_v128_dce_order_body() -> Array[Int32] {
  let b : Array[Int32] = [0x23, 0x01, 0x1A] // global.get 1; drop
  e2e_e59_vconst(b, [9, 9, 9, 9])
  b.append([0x24, 0x00])
  e2e_e59_vconst(b, [8, 8, 8, 8])
  b.append([0x24, 0x00, 0x23, 0x00])
  e2e_e59_fold_v128(b)
  b.append([0x20, 0x00])
  b
}

// ---------------------------------------------------------------------------
// SIMD S6b: signaling NaN の quieting 検証（E60-*）。
//
// f32x4/f64x2 の min/max と ceil/floor/trunc/nearest は signaling NaN 入力に
// 対して quiet bit（f32: bit22 = 0x00400000、f64: bit51 = 0x0008000000000000）の
// 立った arithmetic NaN を返さなければならない。E57 の NaN 正規化 fold は NaN を
// canonical へ置換するため quiet bit の有無を区別できない。E60 では結果を整数
// lane（i32x4.extract_lane / i64x2.extract_lane）として取り出し、
//   - NaN lane（abs > max finite）は quiet bit が立っていれば canonical quiet NaN
//     （0x7FC00000 / 0x7FF8000000000000）へ、立っていなければ signaling sentinel
//     （0x7FA00000 / 0x7FF4000000000000）へ正規化する。これで NaN 性と quiet bit を
//     ビットで検証し、payload の target 差は許容する（Node engine は min/max の
//     NaN を canonical 化し、MoonBit native は payload を保持する）。
//   - 非 NaN lane は生ビットのまま（±0 の符号・inf・subnormal・通常値をビット一致で
//     検証する）。
// qNaN の payload 不変は、qNaN のみの入力に rounding を適用して生ビット fold
// （exact fold）で確認する（rounding は全 target で qNaN payload を保持する）。
// pmin/pmax はオペランド選択の仕様（ラップ・quiet 化しない）を、sNaN を第 1
// オペランドに含む入力で生ビット fold により確認する。
// ---------------------------------------------------------------------------

///|
/// E60: スタック上の f32x4 結果を local 1（v128）へ保存し、全 4 lane を整数
/// ビットとして quiet 検査付きでチェックサムへ畳み込む。local 0 = i64 acc、
/// local 1 = v128 結果、local 2 = i32 bits、local 3 = i32 NaN フラグを前提とする。
/// NaN lane は quiet bit が立てば 0x7FC00000、立たなければ 0x7FA00000 に正規化し、
/// 非 NaN lane は生ビットのまま `i64.extend_i32_u` で畳む。
fn e2e_e60_fold_quiet_f32x4(b : Array[Int32], start_index : Int32) -> Unit {
  b.append([0x21, 0x01]) // local.set 1 (v128)
  for lane = 0; lane < 4; lane = lane + 1 {
    b.append([0x20, 0x01, 0xFD, 0x1B, lane, 0x21, 0x02]) // bits (i32)
    b.append([0x20, 0x00]) // local.get 0 (acc)
    // nan = (bits & 0x7fffffff) >u 0x7f800000
    b.append([0x20, 0x02])
    e2e_i32_const(b, 0x7FFFFFFF)
    b.push(0x71) // i32.and
    e2e_i32_const(b, 0x7F800000)
    b.push(0x4B) // i32.gt_u
    b.append([0x21, 0x03]) // local.set 3 (nan)
    // nan_val = select(0x7FC00000, 0x7FA00000, bits & 0x00400000)
    e2e_i32_const(b, 0x7FC00000)
    e2e_i32_const(b, 0x7FA00000)
    b.append([0x20, 0x02])
    e2e_i32_const(b, 0x00400000)
    b.push(0x71) // i32.and
    b.push(0x1B) // select（quiet bit 非ゼロなら canonical）
    // norm = select(nan_val, bits, nan)
    b.append([0x20, 0x02])
    b.append([0x20, 0x03])
    b.push(0x1B) // select
    b.push(0xAD) // i64.extend_i32_u
    e2e_e53_acc_i64(b, start_index + lane)
    b.append([0x21, 0x00]) // local.set 0
  }
}

///|
/// E60: スタック上の f64x2 結果を local 1（v128）へ保存し、全 2 lane を整数
/// ビットとして quiet 検査付きで畳み込む。local 0 = i64 acc、local 1 = v128 結果、
/// local 2 = i64 bits、local 3 = i32 NaN フラグを前提とする。NaN lane は quiet bit
/// が立てば 0x7FF8000000000000、立たなければ 0x7FF4000000000000 に正規化する。
fn e2e_e60_fold_quiet_f64x2(b : Array[Int32], start_index : Int32) -> Unit {
  b.append([0x21, 0x01]) // local.set 1 (v128)
  for lane = 0; lane < 2; lane = lane + 1 {
    b.append([0x20, 0x01, 0xFD, 0x1D, lane, 0x21, 0x02]) // bits (i64)
    b.append([0x20, 0x00]) // local.get 0 (acc)
    // nan = (bits & 0x7fffffffffffffff) >u 0x7ff0000000000000
    b.append([0x20, 0x02])
    b.push(0x42)
    b.append(e2e_sleb64(0x7FFFFFFFFFFFFFFFL))
    b.push(0x83) // i64.and
    b.push(0x42)
    b.append(e2e_sleb64(0x7FF0000000000000L))
    b.push(0x56) // i64.gt_u
    b.append([0x21, 0x03]) // local.set 3 (nan i32)
    // nan_val = select(0x7FF8000000000000, 0x7FF4000000000000, quiet != 0)
    b.push(0x42)
    b.append(e2e_sleb64(0x7FF8000000000000L))
    b.push(0x42)
    b.append(e2e_sleb64(0x7FF4000000000000L))
    b.append([0x20, 0x02])
    b.push(0x42)
    b.append(e2e_sleb64(0x0008000000000000L))
    b.push(0x83) // i64.and
    b.push(0x50) // i64.eqz
    b.push(0x45) // i32.eqz（quiet bit 非ゼロなら 1）
    b.push(0x1B) // select
    // norm = select(nan_val, bits, nan)
    b.append([0x20, 0x02])
    b.append([0x20, 0x03])
    b.push(0x1B) // select
    e2e_e53_acc_i64(b, start_index + lane)
    b.append([0x21, 0x00]) // local.set 0
  }
}

///|
/// E60: スタック上の f32x4 結果を local 1（v128）へ保存し、全 4 lane の生ビット
/// （`i32x4.extract_lane` → `i64.extend_i32_u`）をそのまま畳み込む。pmin/pmax の
/// オペランド選択ビット（sNaN 未 quiet 化・qNaN payload 保持）と、rounding の
/// qNaN payload 不変の検査に使う。local 0 = i64 acc、local 1 = v128 を前提とする。
fn e2e_e60_fold_bits_f32x4(b : Array[Int32], start_index : Int32) -> Unit {
  b.append([0x21, 0x01]) // local.set 1 (v128)
  for lane = 0; lane < 4; lane = lane + 1 {
    b.append([0x20, 0x00]) // local.get 0 (acc)
    b.append([0x20, 0x01, 0xFD, 0x1B, lane]) // i32x4.extract_lane
    b.push(0xAD) // i64.extend_i32_u
    e2e_e53_acc_i64(b, start_index + lane)
    b.append([0x21, 0x00])
  }
}

///|
/// E60: スタック上の f64x2 結果を local 1（v128）へ保存し、全 2 lane の生ビット
/// （`i64x2.extract_lane`）をそのまま畳み込む。local 0 = i64 acc、local 1 = v128 を
/// 前提とする。
fn e2e_e60_fold_bits_f64x2(b : Array[Int32], start_index : Int32) -> Unit {
  b.append([0x21, 0x01]) // local.set 1 (v128)
  for lane = 0; lane < 2; lane = lane + 1 {
    b.append([0x20, 0x00]) // local.get 0 (acc)
    b.append([0x20, 0x01, 0xFD, 0x1D, lane]) // i64x2.extract_lane
    e2e_e53_acc_i64(b, start_index + lane)
    b.append([0x21, 0x00])
  }
}

///|
/// E60-quiet-f32x4 の body: f32x4.min/max（4 入力対）と
/// f32x4.ceil/floor/trunc/nearest（5 ベクタ）へ sNaN（0x7FA00000 等）・qNaN・
/// ±0・±inf・subnormal・通常値を与え、quiet 検査付き整数ビット fold で検証する。
/// さらに qNaN のみのベクタへ rounding を適用し、exact fold で qNaN payload の
/// 不変も確認する。local 0 = i64 acc、local 1 = v128、local 2/3 = i32 作業用。
fn e2e_e60_quiet_f32_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let mut idx = 0
  let pairs = [
    // [sNaN, qNaN, +0, -inf] と [1.0, 2.0, -0, 1.0]
    (
      e2e_e57_f32x4_bytes([0x7FA00000, 0x7FC00123, 0x00000000, 0xFF800000]),
      e2e_e57_f32x4_bytes([0x3F800000, 0x40000000, 0x80000000, 0x3F800000]),
    ),
    // [1.0, 2.0, -0, +inf] と [負 sNaN, 負 qNaN, +0, -inf]（NaN が第 2 引数）
    (
      e2e_e57_f32x4_bytes([0x3F800000, 0x40000000, 0x80000000, 0x7F800000]),
      e2e_e57_f32x4_bytes([0xFFA00001, 0xFFC00001, 0x00000000, 0xFF800000]),
    ),
    // [最大 sNaN, 負 sNaN, +0, 3.0] と [負 sNaN, 正 sNaN, -0, 2.0]
    (
      e2e_e57_f32x4_bytes([0x7FBFFFFF, 0xFFA00002, 0x00000000, 0x40400000]),
      e2e_e57_f32x4_bytes([0xFFA00001, 0x7FA00003, 0x80000000, 0x40000000]),
    ),
    // 非 NaN 境界: [+inf, -inf, 最小 subnormal, -最小 subnormal] と
    // [+inf, -inf, +0, 1.0]
    (
      e2e_e57_f32x4_bytes([0x7F800000, 0xFF800000, 0x00000001, 0x80000001]),
      e2e_e57_f32x4_bytes([0x7F800000, 0xFF800000, 0x00000000, 0x3F800000]),
    ),
  ]
  for pair in pairs {
    let (va, vb) = pair
    for sub in [0xE8, 0xE9] {
      // f32x4.min / f32x4.max
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e57_op(b, sub)
      e2e_e60_fold_quiet_f32x4(b, idx)
      idx += 4
    }
  }
  let vecs = [
    // [sNaN, qNaN payload, 0.5, -0.5]
    e2e_e57_f32x4_bytes([0x7FA00000, 0x7FC00123, 0x3F000000, 0xBF000000]),
    // [負 sNaN, 負 qNaN, 1.5, -1.5]
    e2e_e57_f32x4_bytes([0xFFA00001, 0xFFC00001, 0x3FC00000, 0xBFC00000]),
    // [最大 sNaN, +inf, -inf, 2.5]
    e2e_e57_f32x4_bytes([0x7FBFFFFF, 0x7F800000, 0xFF800000, 0x40200000]),
    // [+0, -0, 1.9999999, -1.9999999]
    e2e_e57_f32x4_bytes([0x00000000, 0x80000000, 0x3FFFFFFF, 0xBFFFFFFF]),
    // [±最小 subnormal, 16777215.0, -16777216.0]
    e2e_e57_f32x4_bytes([0x00000001, 0x80000001, 0x4B7FFFFF, 0xCB800000]),
  ]
  for v in vecs {
    for sub in [0x67, 0x68, 0x69, 0x6A] {
      // f32x4.ceil / floor / trunc / nearest
      e2e_e51_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e60_fold_quiet_f32x4(b, idx)
      idx += 4
    }
  }
  // qNaN payload 不変（rounding は全 target で payload を保持する）。
  let qvec = e2e_e57_f32x4_bytes([
    0x7FC00000, 0x7FC00123, 0xFFC00001, 0x7FFFFFFF,
  ])
  for sub in [0x67, 0x68, 0x69, 0x6A] {
    e2e_e51_vconst(b, qvec)
    e2e_e57_op(b, sub)
    e2e_e60_fold_bits_f32x4(b, idx)
    idx += 4
  }
  b.append([0x20, 0x00]) // local.get 0
  b
}

///|
/// E60-quiet-f64x2 の body: f64x2.min/max（5 入力対）と
/// f64x2.ceil/floor/trunc/nearest（9 ベクタ）へ sNaN（0x7FF4000000000000 等）・
/// qNaN・±0・±inf・subnormal・2^52 境界を与え、quiet 検査付き整数ビット fold で
/// 検証する。さらに qNaN のみの 2 ベクタへ rounding を適用し、exact fold で
/// qNaN payload の不変も確認する。local 0 = i64 acc、local 1 = v128、
/// local 2 = i64 bits、local 3 = i32 NaN フラグ。
fn e2e_e60_quiet_f64_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let mut idx = 0
  let pairs = [
    // [sNaN, qNaN payload] と [1.0, 2.0]
    (
      e2e_e57_f64x2_bytes([0x7FF4000000000000L, 0x7FF8000000000123L]),
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0x4000000000000000L]),
    ),
    // [1.0, 2.0] と [負 sNaN, 負 qNaN]（NaN が第 2 引数）
    (
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0x4000000000000000L]),
      e2e_e57_f64x2_bytes([0xFFF4000000000000L, 0xFFF8000000000001L]),
    ),
    // [最大 sNaN, 負 sNaN] と [負 sNaN, 正 sNaN]
    (
      e2e_e57_f64x2_bytes([0x7FF7FFFFFFFFFFFFL, 0xFFF4000000000002L]),
      e2e_e57_f64x2_bytes([0xFFF4000000000001L, 0x7FF4000000000003L]),
    ),
    // [-0, +inf] と [+0, -inf]
    (
      e2e_e57_f64x2_bytes([0x8000000000000000L, 0x7FF0000000000000L]),
      e2e_e57_f64x2_bytes([0x0000000000000000L, 0xFFF0000000000000L]),
    ),
    // [最小 subnormal, -最小 subnormal] と [+0, 1.0]
    (
      e2e_e57_f64x2_bytes([0x0000000000000001L, 0x8000000000000001L]),
      e2e_e57_f64x2_bytes([0x0000000000000000L, 0x3FF0000000000000L]),
    ),
  ]
  for pair in pairs {
    let (va, vb) = pair
    for sub in [0xF4, 0xF5] {
      // f64x2.min / f64x2.max
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e57_op(b, sub)
      e2e_e60_fold_quiet_f64x2(b, idx)
      idx += 2
    }
  }
  let vecs = [
    // [sNaN, qNaN payload]
    e2e_e57_f64x2_bytes([0x7FF4000000000000L, 0x7FF8000000000123L]),
    // [負 sNaN, 負 qNaN]
    e2e_e57_f64x2_bytes([0xFFF4000000000001L, 0xFFF8000000000001L]),
    // [最大 sNaN, 0.5]
    e2e_e57_f64x2_bytes([0x7FF7FFFFFFFFFFFFL, 0x3FE0000000000000L]),
    // [-0.5, 1.5]
    e2e_e57_f64x2_bytes([0xBFE0000000000000L, 0x3FF8000000000000L]),
    // [-1.5, 2.5]
    e2e_e57_f64x2_bytes([0xBFF8000000000000L, 0x4004000000000000L]),
    // [+0, -0]
    e2e_e57_f64x2_bytes([0x0000000000000000L, 0x8000000000000000L]),
    // [1.999..., -1.999...]
    e2e_e57_f64x2_bytes([0x3FFFFFFFFFFFFFFFL, 0xBFFFFFFFFFFFFFFFL]),
    // [+inf, -inf]
    e2e_e57_f64x2_bytes([0x7FF0000000000000L, 0xFFF0000000000000L]),
    // [2^52, -2^52]
    e2e_e57_f64x2_bytes([0x4330000000000000L, 0xC330000000000000L]),
  ]
  for v in vecs {
    for sub in [0x74, 0x75, 0x7A, 0x94] {
      // f64x2.ceil / floor / trunc / nearest
      e2e_e51_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e60_fold_quiet_f64x2(b, idx)
      idx += 2
    }
  }
  // qNaN payload 不変（exact fold）。
  let qvecs = [
    e2e_e57_f64x2_bytes([0x7FF8000000000000L, 0x7FF8000000000123L]),
    e2e_e57_f64x2_bytes([0xFFF8000000000001L, 0x7FFFFFFFFFFFFFFFL]),
  ]
  for v in qvecs {
    for sub in [0x74, 0x75, 0x7A, 0x94] {
      e2e_e51_vconst(b, v)
      e2e_e57_op(b, sub)
      e2e_e60_fold_bits_f64x2(b, idx)
      idx += 2
    }
  }
  b.append([0x20, 0x00]) // local.get 0
  b
}

///|
/// E60-pminpmax-f32x4 の body: f32x4.pmin/pmax を 5 入力対へ適用し、結果の全 lane
/// を生ビット fold で検証する。第 1 オペランドが sNaN（0x7FA00000 等）の lane で
/// 結果が quiet 化されずにそのまま選択されること、qNaN payload が保持されること、
/// ±0 の ties で第 1 オペランドが勝つこと、第 2 オペランドの sNaN は選択されない
/// ことを固定する。local 0 = i64 acc、local 1 = v128。
fn e2e_e60_pminpmax_f32_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let mut idx = 0
  let pairs = [
    // 第 1 オペランドが sNaN/qNaN、±0 ties。
    (
      e2e_e57_f32x4_bytes([0x7FA00000, 0x7FC00123, 0x00000000, 0x80000000]),
      e2e_e57_f32x4_bytes([0x3F800000, 0x40000000, 0x80000000, 0x00000000]),
    ),
    // 第 2 オペランドが sNaN/qNaN、±0 ties。
    (
      e2e_e57_f32x4_bytes([0x3F800000, 0x40000000, 0x80000000, 0x00000000]),
      e2e_e57_f32x4_bytes([0xFFA00001, 0xFFC00001, 0x00000000, 0x80000000]),
    ),
    // 大小順序（3/1、-2/-3、+inf/+inf、-inf/1.0）。
    (
      e2e_e57_f32x4_bytes([0x40400000, 0xC0000000, 0x7F800000, 0xFF800000]),
      e2e_e57_f32x4_bytes([0x3F800000, 0xC0400000, 0x7F800000, 0x3F800000]),
    ),
    // 両側 NaN（第 1 オペランド負 sNaN/qNaN、第 2 オペランド qNaN/sNaN）と ±0。
    (
      e2e_e57_f32x4_bytes([0xFFA00002, 0xFFC00002, 0x00000000, 0xFF800000]),
      e2e_e57_f32x4_bytes([0x7FC00003, 0x7FA00004, 0x80000000, 0x7F800000]),
    ),
    // subnormal・等値。
    (
      e2e_e57_f32x4_bytes([0x00000001, 0x80000001, 0x00000001, 0x80000000]),
      e2e_e57_f32x4_bytes([0x00000000, 0x3F800000, 0x00000001, 0x80000000]),
    ),
  ]
  for pair in pairs {
    let (va, vb) = pair
    for sub in [0xEA, 0xEB] {
      // f32x4.pmin / f32x4.pmax
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e57_op(b, sub)
      e2e_e60_fold_bits_f32x4(b, idx)
      idx += 4
    }
  }
  b.append([0x20, 0x00])
  b
}

///|
/// E60-pminpmax-f64x2 の body: f64x2.pmin/pmax を 5 入力対へ適用し、結果の全 lane
/// を生ビット fold で検証する。第 1 オペランドの sNaN（0x7FF4000000000000 等）が
/// quiet 化されずに選択されること、qNaN payload 保持、±0 ties、大小順序、
/// subnormal を固定する。
fn e2e_e60_pminpmax_f64_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let mut idx = 0
  let pairs = [
    // 第 1 オペランドが sNaN/qNaN。
    (
      e2e_e57_f64x2_bytes([0x7FF4000000000000L, 0x7FF8000000000123L]),
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0x4000000000000000L]),
    ),
    // 第 2 オペランドが負 sNaN、±0 ties。
    (
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0x8000000000000000L]),
      e2e_e57_f64x2_bytes([0xFFF4000000000001L, 0x0000000000000000L]),
    ),
    // 大小順序（3/1、-inf/+inf）。
    (
      e2e_e57_f64x2_bytes([0x4008000000000000L, 0xFFF0000000000000L]),
      e2e_e57_f64x2_bytes([0x3FF0000000000000L, 0x7FF0000000000000L]),
    ),
    // 両側 NaN（第 1 オペランド負 sNaN、第 2 オペランド qNaN）と ±0。
    (
      e2e_e57_f64x2_bytes([0xFFF4000000000002L, 0x0000000000000000L]),
      e2e_e57_f64x2_bytes([0x7FF8000000000003L, 0x8000000000000000L]),
    ),
    // subnormal。
    (
      e2e_e57_f64x2_bytes([0x0000000000000001L, 0x8000000000000001L]),
      e2e_e57_f64x2_bytes([0x0000000000000000L, 0x0000000000000001L]),
    ),
  ]
  for pair in pairs {
    let (va, vb) = pair
    for sub in [0xF6, 0xF7] {
      // f64x2.pmin / f64x2.pmax
      e2e_e51_vconst(b, va)
      e2e_e51_vconst(b, vb)
      e2e_e57_op(b, sub)
      e2e_e60_fold_bits_f64x2(b, idx)
      idx += 2
    }
  }
  b.append([0x20, 0x00])
  b
}

// ---------------------------------------------------------------------------
// Phase 7-call: 直接呼び出し（E61）。
// ---------------------------------------------------------------------------

///|
/// E61: v128 チェックサム畳み込み。スタック上の v128 を `vec_local` へ保存し、
/// `acc_local` を 131 倍して lane 0..3 を `i64.extend_i32_u` で足し込む。
/// 呼び出し側で `acc_local` を 0 に初期化し、v128 を積んでから呼ぶ。
fn e2e_e61_fold_v128(
  b : Array[Int32],
  acc_local : Int32,
  vec_local : Int32,
) -> Unit {
  b.append([0x21, vec_local]) // local.set vec
  for lane in [0, 1, 2, 3] {
    b.append([0x20, acc_local, 0x42])
    b.append(e2e_sleb64(131L))
    b.append([0x7E]) // i64.mul
    b.append([0x20, vec_local, 0xFD, 0x1B, lane, 0xAD, 0x7C, 0x21, acc_local])
    // local.get vec; i32x4.extract_lane lane; i64.extend_i32_u; i64.add; local.set acc
  }
}

///|
/// E61-call-scalar-types の関数列: i32/i64/f32/f64 の 1 引数・1 結果 callee
/// 4 個（add7 / mix64 / scale32 / scale64）を caller が順に呼び、i64 へ畳む。
/// caller は i32→i64.extend_i32_s、f32→i32.reinterpret_f32→i64.extend_i32_u、
/// f64→i64.reinterpret_f64 で各結果を混ぜる。
fn e2e_e61_scalar_types_bodies() -> Array[(Array[Int32], Array[Int32])] {
  let add7 : Array[Int32] = [0x20, 0x00, 0x41, 0x07, 0x6A]
  let mix64 : Array[Int32] = [0x20, 0x00, 0x42]
  mix64.append(e2e_sleb64(3L))
  mix64.append([0x7E, 0x42])
  mix64.append(e2e_sleb64(0x0123456789ABCDEFL))
  mix64.append([0x85]) // i64.xor
  let scale32 : Array[Int32] = [0x20, 0x00]
  e2e_f32_const(scale32, 0x3FC00000) // 1.5f
  scale32.push(0x94) // f32.mul
  let scale64 : Array[Int32] = [0x20, 0x00]
  e2e_f64_const(scale64, 0x3FD0000000000000L) // 0.25
  scale64.push(0xA2) // f64.mul
  let caller : Array[Int32] = []
  caller.append([0x20, 0x00, 0x10, 0x00, 0xAC]) // i32: add7(a) → i64
  caller.append([0x20, 0x01, 0x10, 0x01, 0x7C]) // + mix64(b)
  caller.append([0x20, 0x02, 0x10, 0x02, 0xBC, 0xAD, 0x7C]) // + bits(scale32(c))
  caller.append([0x20, 0x03, 0x10, 0x03, 0xBD, 0x7C]) // + bits(scale64(d))
  [([0], add7), ([0], mix64), ([0], scale32), ([0], scale64), ([0], caller)]
}

///|
/// E61-call-void-order の関数列: 0 結果の bump(x) が mutable i32 global 0 に
/// x を加算する。step(x) は bump(x) → bump(2*x) を呼ぶ 0 結果関数、caller は
/// step(10) → step(1) の後に global 0 を返す（評価順・0 結果・ネスト）。
fn e2e_e61_void_order_bodies() -> Array[(Array[Int32], Array[Int32])] {
  let bump : Array[Int32] = [0x23, 0x00, 0x20, 0x00, 0x6A, 0x24, 0x00]
  let step : Array[Int32] = [
    0x20, 0x00, 0x10, 0x00, 0x20, 0x00, 0x41, 0x02, 0x6C, 0x10, 0x00,
  ]
  let f : Array[Int32] = [
    0x41, 0x0A, 0x10, 0x01, 0x41, 0x01, 0x10, 0x01, 0x23, 0x00,
  ]
  [([0], bump), ([0], step), ([0], f)]
}

///|
/// E61-call-global-mem の関数列: touch(addr, val) は mutable global 0 に val を
/// 加算し、memory[addr] へ i32.store して新しい global 0 を返す。caller は
/// touch(x, 11) → touch(x+4, 22) の後、global と 2 つの load を順に i64
/// チェックサムへ畳む（callee の global/memory 副作用と順序）。
fn e2e_e61_global_mem_bodies() -> Array[(Array[Int32], Array[Int32])] {
  let touch : Array[Int32] = [
    0x23, 0x00, 0x20, 0x01, 0x6A, 0x24, 0x00, // g += val
     0x20, 0x00, 0x20, 0x01, 0x36, 0x02, 0x00, // i32.store align=2 offset=0
     0x23, 0x00,
  ]
  let f : Array[Int32] = []
  // acc = touch(x, 11)
  f.append([0x20, 0x00, 0x41, 0x0B, 0x10, 0x00, 0xAC, 0x21, 0x01])
  // acc = acc*1000 + touch(x+4, 22)
  f.append([0x20, 0x00, 0x41, 0x04, 0x6A, 0x41, 0x16, 0x10, 0x00, 0xAC])
  f.append([0x20, 0x01, 0x42])
  f.append(e2e_sleb64(1000L))
  f.append([0x7E, 0x7C, 0x21, 0x01])
  // acc = acc*1000 + i32.load(x)
  f.append([0x20, 0x00, 0x28, 0x02, 0x00, 0xAC])
  f.append([0x20, 0x01, 0x42])
  f.append(e2e_sleb64(1000L))
  f.append([0x7E, 0x7C, 0x21, 0x01])
  // acc = acc*1000 + i32.load(x+4)
  f.append([0x20, 0x00, 0x41, 0x04, 0x6A, 0x28, 0x02, 0x00, 0xAC])
  f.append([0x20, 0x01, 0x42])
  f.append(e2e_sleb64(1000L))
  f.append([0x7E, 0x7C, 0x21, 0x01])
  // acc = acc*1000 + global.get 0
  f.append([0x23, 0x00, 0xAC])
  f.append([0x20, 0x01, 0x42])
  f.append(e2e_sleb64(1000L))
  f.append([0x7E, 0x7C, 0x21, 0x01])
  f.append([0x20, 0x01])
  [([0], touch), ([1, 1, 0x7E], f)]
}

///|
/// E61-call-recursion の関数列: fact(n) は自己再帰、is_even(n)/is_odd(n) は
/// 相互再帰（3 関数は同じシグネチャなので slot 0/1/2 を使い分ける）。caller は
/// fact(a)・is_even(b)・is_odd(b) を呼び、((fact*1000 + even)*1000 + odd) を返す。
fn e2e_e61_recursion_bodies() -> Array[(Array[Int32], Array[Int32])] {
  let fact : Array[Int32] = [
    0x20, 0x00, 0x41, 0x01, 0x4C, 0x04, 0x7F, // if n <= 1
     0x41, 0x01, // then 1
     0x05, // else
     0x20, 0x00, 0x20, 0x00, 0x41, 0x01, 0x6B, 0x10, 0x00, 0x6C, // n * fact(n-1)
     0x0B,
  ]
  let even : Array[Int32] = [
    0x20, 0x00, 0x45, 0x04, 0x7F, // if n == 0
     0x41, 0x01, // then 1
     0x05, // else
     0x20, 0x00, 0x41, 0x01, 0x6B, 0x10, 0x02, // is_odd(n-1)
     0x0B,
  ]
  let odd : Array[Int32] = [
    0x20, 0x00, 0x45, 0x04, 0x7F, // if n == 0
     0x41, 0x00, // then 0
     0x05, // else
     0x20, 0x00, 0x41, 0x01, 0x6B, 0x10, 0x01, // is_even(n-1)
     0x0B,
  ]
  let f : Array[Int32] = []
  f.append([0x20, 0x00, 0x10, 0x00, 0xAC]) // fact(a)
  f.append([0x42])
  f.append(e2e_sleb64(1000L))
  f.append([0x7E])
  f.append([0x20, 0x01, 0x10, 0x01, 0xAC, 0x7C]) // + is_even(b)
  f.append([0x42])
  f.append(e2e_sleb64(1000L))
  f.append([0x7E])
  f.append([0x20, 0x01, 0x10, 0x02, 0xAC, 0x7C]) // + is_odd(b)
  [([0], fact), ([0], even), ([0], odd), ([0], f)]
}

///|
/// E61-call-arg-order の関数列: combine(a, b) = a*100 + b。caller は
/// 引数 1 の評価で global 0 = x+1 にしてその値を積み、引数 2 の評価で
/// global 0 = x+2 にしてその値を積んでから combine を呼ぶ。最後の global 0 も
/// 結果へ混ぜるので、引数の評価順・受け渡し順・副作用の順序が値に現れる。
fn e2e_e61_arg_order_bodies() -> Array[(Array[Int32], Array[Int32])] {
  let combine : Array[Int32] = [0x20, 0x00, 0x41]
  combine.append(e2e_sleb64(100L))
  combine.append([0x6C, 0x20, 0x01, 0x6A])
  let f : Array[Int32] = [
    // 引数 1: g = x+1; g.get
    0x20, 0x00, 0x41, 0x01, 0x6A, 0x24, 0x00, 0x23, 0x00,
    // 引数 2: g = x+2; g.get
     0x20, 0x00, 0x41, 0x02, 0x6A, 0x24, 0x00, 0x23, 0x00,
    // combine(arg1, arg2) * 1000 + g
     0x10, 0x00, 0x41, 0xE8, 0x07, 0x6C, 0x23, 0x00, 0x6A,
  ]
  [([0], combine), ([0], f)]
}

///|
/// E61-call-unused-result の関数列: side(x) は global 0 に x を加算して x*2 を
/// 返す。caller は 2 回呼んで結果を drop し、global 0 を返す（未使用結果でも
/// 呼び出しと副作用が残ることの検査）。
fn e2e_e61_unused_result_bodies() -> Array[(Array[Int32], Array[Int32])] {
  let side : Array[Int32] = [
    0x23, 0x00, 0x20, 0x00, 0x6A, 0x24, 0x00, // g += x
     0x20, 0x00, 0x41, 0x02, 0x6C, // return x * 2
  ]
  let f : Array[Int32] = [
    0x41, 0x07, 0x10, 0x00, 0x1A, // side(7); drop
     0x41, 0x05, 0x10, 0x00, 0x1A, // side(5); drop
     0x23, 0x00,
  ]
  [([0], side), ([0], f)]
}

///|
/// E61-call-trap-unreachable の関数列: boom(x) は x > 0 なら unreachable、
/// そうでなければ x+1 を返す。wrap(x) は boom(x) を呼び、caller f(x) は
/// wrap(x) を呼ぶ（3 関数は同じシグネチャで slot 0/1/2）。trap が caller まで
/// 伝播することを検証する。
fn e2e_e61_trap_unreachable_bodies() -> Array[(Array[Int32], Array[Int32])] {
  let boom : Array[Int32] = [
    0x20, 0x00, 0x41, 0x00, 0x4A, 0x04, 0x40, 0x00, 0x0B, // if x > 0 { unreachable }
     0x20, 0x00, 0x41, 0x01, 0x6A,
  ]
  let wrap : Array[Int32] = [0x20, 0x00, 0x10, 0x00]
  let f : Array[Int32] = [0x20, 0x00, 0x10, 0x01]
  [([0], boom), ([0], wrap), ([0], f)]
}

///|
/// E61-call-trap-oob の関数列: peek(addr) は memory[addr] を i32.load する。
/// caller f(x) は peek(x + 65530) を呼び、x=10 で 1 ページの境界を越えて
/// out of bounds trap になる（callee 内の trap が caller まで伝播）。
fn e2e_e61_trap_oob_bodies() -> Array[(Array[Int32], Array[Int32])] {
  let peek : Array[Int32] = [0x20, 0x00, 0x28, 0x02, 0x00]
  let f : Array[Int32] = [0x20, 0x00, 0x41]
  f.append(e2e_sleb64(65530L))
  f.append([0x6A, 0x10, 0x00])
  [([0], peek), ([0], f)]
}

///|
/// E61-call-v128 の関数列: vadd(a, b) は i32x4.add、vxor(v) は v128.xor。
/// caller は i32 引数 2 個を i32x4.splat で v128 にして vadd → vxor と
/// 渡し、結果の 4 lane を i64 チェックサムへ畳む（v128 の引数・戻り値・
/// v128 を運ぶネストした直接呼び出し）。
fn e2e_e61_v128_bodies() -> Array[(Array[Int32], Array[Int32])] {
  let vadd : Array[Int32] = [0x20, 0x00, 0x20, 0x01, 0xFD, 0xAE, 0x01]
  let vx : Array[Int32] = [0x20, 0x00, 0xFD, 0x0C]
  for lane in [0x01020304, 0x11111111, 0x80000000, 0x7FFFFFFF] {
    vx.append(e2e_le32(lane))
  }
  vx.append([0xFD, 0x51]) // v128.xor
  let f : Array[Int32] = []
  f.append([0x20, 0x00, 0xFD, 0x11, 0x20, 0x01, 0xFD, 0x11]) // splat(a), splat(b)
  f.append([0x10, 0x00, 0x10, 0x01]) // vadd → vxor
  f.append([0x42, 0x00, 0x21, 0x03]) // i64.const 0; local.set acc(3)
  e2e_e61_fold_v128(f, 3, 2)
  f.append([0x20, 0x03])
  [([0], vadd), ([0], vx), ([2, 1, 0x7B, 1, 0x7E], f)]
}

// ---------------------------------------------------------------------------
// Phase 7-indirect: funcref table 経由の間接呼び出し（E62）。
//
// E62-indirect-scalar-types: i32/i64/f32/f64 の 4 シグネチャを table 0 経由で
//   呼び分け、引数・結果型と canonical sig の取り違えを i64 チェックサムで固定する。
// E62-indirect-v128: table 0（scalar）と table 1（v128 sig の 2 関数）を使い分け、
//   v128 引数・v128 戻りの call_indirect を連続（table 1 index 0 → 1）で実行する。
// E62-indirect-arg-order: 2 引数 callee への間接呼び出しで、引数評価が global を
//   書き換える。評価順（左→右）とスタック順 [arg1, arg2, index] を値で固定する。
// E62-indirect-recursion: 自己再帰 fact・相互再帰 even/odd を call_indirect で行い、
//   同一 table の index 0/1/2 を使い分ける。
// E62-indirect-callee-global-mem: 間接呼び出しした callee が mutable global と
//   memory を更新し、caller が呼び出し後の global/load を畳み込む。
// E62-indirect-trap-oob / oob-neg / uninitialized / mismatch: 実行時 trap を Node
//   engine オラクルと比較する（OOB は out_of_bounds、未初期化・型不一致は V8 が
//   同じ "function signature mismatch" を返すため indirect_call_type_mismatch）。
// ---------------------------------------------------------------------------

///|
/// E62-indirect-scalar-types: table 0 に i32/i64/f32/f64 の 1 引数 callee 4 個
/// （add7 / mix64 / scale32 / scale64）を置き、caller f(a,b,c,d) が各型の type
/// index 0..3 で間接呼び出しして i64 へ畳む。
fn e2e_e62_scalar_types_bytes() -> Bytes {
  let add7 : Array[Int32] = [0x20, 0x00]
  e2e_i32_const(add7, 7)
  add7.push(0x6A) // i32.add
  let mix64 : Array[Int32] = [0x20, 0x00]
  e2e_i64_const(mix64, 3L)
  mix64.push(0x7E) // i64.mul
  e2e_i64_const(mix64, 0x0123456789ABCDEFL)
  mix64.push(0x85) // i64.xor
  let scale32 : Array[Int32] = [0x20, 0x00]
  e2e_f32_const(scale32, 0x3FC00000) // 1.5
  scale32.push(0x94) // f32.mul
  let scale64 : Array[Int32] = [0x20, 0x00]
  e2e_f64_const(scale64, 0x3FD0000000000000L) // 0.25
  scale64.push(0xA2) // f64.mul
  let f : Array[Int32] = []
  // add7(a): local.get 0; i32.const 0; call_indirect type=0 table=0; i64.extend_i32_s
  f.append([0x20, 0x00, 0x41, 0x00, 0x11, 0x00, 0x00, 0xAC])
  // + mix64(b): local.get 1; i32.const 1; call_indirect type=1 table=0
  f.append([0x20, 0x01, 0x41, 0x01, 0x11, 0x01, 0x00, 0x7C])
  // + bits(scale32(c)): local.get 2; i32.const 2; call_indirect type=2 table=0;
  //   i32.reinterpret_f32; i64.extend_i32_u
  f.append([0x20, 0x02, 0x41, 0x02, 0x11, 0x02, 0x00, 0xBC, 0xAD, 0x7C])
  // + bits(scale64(d)): local.get 3; i32.const 3; call_indirect type=3 table=0;
  //   i64.reinterpret_f64
  f.append([0x20, 0x03, 0x41, 0x03, 0x11, 0x03, 0x00, 0xBD, 0x7C])
  e2e_module_indirect(
    [
      ([0x7F], [0x7F]),
      ([0x7E], [0x7E]),
      ([0x7D], [0x7D]),
      ([0x7C], [0x7C]),
      ([0x7F, 0x7E, 0x7D, 0x7C], [0x7E]),
    ],
    [0, 1, 2, 3, 4],
    [("f", 4)],
    [([0], add7), ([0], mix64), ([0], scale32), ([0], scale64), ([0], f)],
    Some(e2e_tables_funcref([4])),
    None,
    Some(e2e_elem_segments([e2e_elem_active_entry(0, 0, [0, 1, 2, 3])])),
    None,
    [],
  )
}

///|
/// E62-indirect-v128: table 0 に scalar combine(a,b)=a*100+b、table 1 に
/// vadd(v)=v+[1,2,3,4] と vxor(v)=v^[0x11111111,...] の 2 関数（同じ v128
/// シグネチャ）を置く。caller f(x,y) は combine(x,y) の結果を i32x4.splat し、
/// table 1 の index 0 → 1 を v128 シグネチャで連続間接呼び出しして 4 lane を
/// i64 チェックサムへ畳む。
fn e2e_e62_v128_bytes() -> Bytes {
  let combine : Array[Int32] = [0x20, 0x00]
  e2e_i32_const(combine, 100)
  combine.push(0x6C) // i32.mul
  combine.append([0x20, 0x01, 0x6A]) // local.get 1; i32.add
  let vadd : Array[Int32] = [0x20, 0x00, 0xFD, 0x0C]
  for lane in [1, 2, 3, 4] {
    vadd.append(e2e_le32(lane))
  }
  vadd.append([0xFD, 0xAE, 0x01]) // i32x4.add
  let vxor : Array[Int32] = [0x20, 0x00, 0xFD, 0x0C]
  for lane in [0x11111111, 0x22222222, 0x33333333, 0x44444444] {
    vxor.append(e2e_le32(lane))
  }
  vxor.append([0xFD, 0x51]) // v128.xor
  let f : Array[Int32] = []
  // combine(x, y) → i32x4.splat → call_indirect type=1 table=1（index 0）
  f.append([
    0x20, 0x00, 0x20, 0x01, 0x41, 0x00, 0x11, 0x00, 0x00, 0xFD, 0x11, 0x41, 0x00,
    0x11, 0x01, 0x01, 0x21, 0x02,
  ])
  // local.get 2（vadd 結果）→ index 1 → call_indirect type=1 table=1（vxor）
  f.append([0x20, 0x02, 0x41, 0x01, 0x11, 0x01, 0x01, 0x21, 0x02])
  // acc = 0
  f.append([0x42, 0x00, 0x21, 0x03])
  for lane in [0, 1, 2, 3] {
    f.append([0x20, 0x03])
    e2e_i64_const(f, 131L)
    f.push(0x7E) // i64.mul
    f.append([0x20, 0x02, 0xFD, 0x1B, lane, 0xAD, 0x7C, 0x21, 0x03])
  }
  f.append([0x20, 0x03])
  e2e_module_indirect(
    [([0x7F, 0x7F], [0x7F]), ([0x7B], [0x7B]), ([0x7F, 0x7F], [0x7E])],
    [0, 1, 1, 2],
    [("f", 3)],
    [([0], combine), ([0], vadd), ([0], vxor), ([2, 1, 0x7B, 1, 0x7E], f)],
    Some(e2e_tables_funcref([1, 2])),
    None,
    Some(
      e2e_elem_segments([
        e2e_elem_active_entry(0, 0, [0]),
        e2e_elem_active_entry(1, 0, [1, 2]),
      ]),
    ),
    None,
    [],
  )
}

///|
/// E62-indirect-arg-order: combine(a,b)=a*100+b を table 0 の index 0 に置き、
/// caller f(x) は arg1（g=x+1 を書いて g を読む）→ arg2（g=x+2 を書いて g を
/// 読む）→ index 0 の順に積んで call_indirect し、結果を `combine*100 + g` へ
/// 畳む。引数評価順と index が最上位であることを値で固定する。
fn e2e_e62_arg_order_bytes() -> Bytes {
  let combine : Array[Int32] = [0x20, 0x00]
  e2e_i32_const(combine, 100)
  combine.push(0x6C) // i32.mul
  combine.append([0x20, 0x01, 0x6A]) // local.get 1; i32.add
  let f : Array[Int32] = []
  // arg1: g = x + 1; push g
  f.append([0x20, 0x00, 0x41, 0x01, 0x6A, 0x24, 0x00, 0x23, 0x00])
  // arg2: g = x + 2; push g
  f.append([0x20, 0x00, 0x41, 0x02, 0x6A, 0x24, 0x00, 0x23, 0x00])
  // index 0 → call_indirect type=0 table=0
  f.append([0x41, 0x00, 0x11, 0x00, 0x00])
  // combine*100 + g
  e2e_i32_const(f, 100)
  f.push(0x6C)
  f.append([0x23, 0x00, 0x6A])
  e2e_module_indirect(
    [([0x7F, 0x7F], [0x7F]), ([0x7F], [0x7F])],
    [0, 1],
    [("f", 1)],
    [([0], combine), ([0], f)],
    Some(e2e_tables_funcref([1])),
    Some(e2e_globals([e2e_global_i32(0, true)])),
    Some(e2e_elem_segments([e2e_elem_active_entry(0, 0, [0])])),
    None,
    [],
  )
}

///|
/// E62-indirect-recursion: fact（自己再帰）・even・odd（相互再帰）の 3 関数を
/// 同じ (i32)->i32 シグネチャで table 0 の index 0/1/2 に置き、各関数は
/// call_indirect で再帰する。caller f(a,b) も 3 つを間接呼び出しして
/// `fact(a)*10000 + even(b)*100 + odd(b)` を返す。
fn e2e_e62_recursion_bytes() -> Bytes {
  let fact : Array[Int32] = [
    0x20, 0x00, 0x41, 0x01, 0x4C, 0x04, 0x7F, // n <= 1
     0x41, 0x01, 0x05, // then 1; else
     0x20, 0x00, 0x20, 0x00, 0x41, 0x01, 0x6B, 0x41, 0x00, 0x11, 0x00, 0x00, 0x6C, // n * call_indirect(type 0, table 0, index 0)
     0x0B,
  ]
  let even : Array[Int32] = [
    0x20, 0x00, 0x45, 0x04, 0x7F, // n == 0
     0x41, 0x01, 0x05, // then 1; else
     0x20, 0x00, 0x41, 0x01, 0x6B, 0x41, 0x02, 0x11, 0x00, 0x00, // odd(n-1)
     0x0B,
  ]
  let odd : Array[Int32] = [
    0x20, 0x00, 0x45, 0x04, 0x7F, // n == 0
     0x41, 0x00, 0x05, // then 0; else
     0x20, 0x00, 0x41, 0x01, 0x6B, 0x41, 0x01, 0x11, 0x00, 0x00, // even(n-1)
     0x0B,
  ]
  let f : Array[Int32] = []
  f.append([0x20, 0x00, 0x41, 0x00, 0x11, 0x00, 0x00, 0xAC]) // fact(a) → i64
  e2e_i64_const(f, 10000L)
  f.append([0x7E]) // * 10000
  f.append([0x20, 0x01, 0x41, 0x01, 0x11, 0x00, 0x00, 0xAC]) // even(b) → i64
  e2e_i64_const(f, 100L)
  f.append([0x7E, 0x7C]) // * 100; +
  f.append([0x20, 0x01, 0x41, 0x02, 0x11, 0x00, 0x00, 0xAC, 0x7C]) // + odd(b)
  e2e_module_indirect(
    [([0x7F], [0x7F]), ([0x7F, 0x7F], [0x7E])],
    [0, 0, 0, 1],
    [("f", 3)],
    [([0], fact), ([0], even), ([0], odd), ([0], f)],
    Some(e2e_tables_funcref([3])),
    None,
    Some(e2e_elem_segments([e2e_elem_active_entry(0, 0, [0, 1, 2])])),
    None,
    [],
  )
}

///|
/// E62-indirect-callee-global-mem: touch(addr,val) は mutable global 0 に val を
/// 加算し、memory[addr] へ i32.store して新しい global 0 を返す。caller f(x) は
/// touch(x, 11) → touch(x+4, 22) を call_indirect し、その後 i32.load(x)・
/// i32.load(x+4)・global 0 を順に i64 チェックサムへ畳む。
fn e2e_e62_callee_global_mem_bytes() -> Bytes {
  let touch : Array[Int32] = [
    0x23, 0x00, 0x20, 0x01, 0x6A, 0x24, 0x00, // g += val
     0x20, 0x00, 0x20, 0x01, 0x36, 0x02, 0x00, // i32.store align=2 offset=0
     0x23, 0x00,
  ]
  let f : Array[Int32] = []
  // acc = touch(x, 11)
  f.append([0x20, 0x00])
  e2e_i32_const(f, 11)
  f.append([0x41, 0x00, 0x11, 0x00, 0x00, 0xAD, 0x21, 0x01])
  // acc = acc*1000 + touch(x+4, 22)
  f.append([0x20, 0x01])
  e2e_i64_const(f, 1000L)
  f.push(0x7E) // i64.mul
  f.append([0x20, 0x00])
  e2e_i32_const(f, 4)
  f.push(0x6A) // i32.add
  e2e_i32_const(f, 22)
  f.append([0x41, 0x00, 0x11, 0x00, 0x00, 0xAD, 0x7C, 0x21, 0x01])
  // acc = acc*1000 + i32.load(x)
  f.append([0x20, 0x01])
  e2e_i64_const(f, 1000L)
  f.push(0x7E)
  f.append([0x20, 0x00, 0x28, 0x02, 0x00, 0xAD, 0x7C, 0x21, 0x01])
  // acc = acc*1000 + i32.load(x+4)
  f.append([0x20, 0x01])
  e2e_i64_const(f, 1000L)
  f.push(0x7E)
  f.append([0x20, 0x00])
  e2e_i32_const(f, 4)
  f.push(0x6A) // i32.add
  f.append([0x28, 0x02, 0x00, 0xAD, 0x7C, 0x21, 0x01])
  // acc = acc*1000 + global.get 0
  f.append([0x20, 0x01])
  e2e_i64_const(f, 1000L)
  f.push(0x7E)
  f.append([0x23, 0x00, 0xAD, 0x7C, 0x21, 0x01])
  f.append([0x20, 0x01])
  e2e_module_indirect(
    [([0x7F, 0x7F], [0x7F]), ([0x7F], [0x7E])],
    [0, 1],
    [("f", 1)],
    [([0], touch), ([1, 1, 0x7E], f)],
    Some(e2e_tables_funcref([1])),
    Some(e2e_globals([e2e_global_i32(10, true)])),
    Some(e2e_elem_segments([e2e_elem_active_entry(0, 0, [0])])),
    Some(1),
    [],
  )
}

///|
/// E62-indirect-trap-oob / oob-neg / uninitialized 用の共通モジュール:
/// type 0 = ()->i32 の target を func 0、type 1 = (i32)->i32 の caller f を
/// func 1 とし、table 0（min 2）の index 0 だけに elem [0] を置く。caller は
/// 引数 x を table index として `call_indirect type=0 table=0` する。
/// x=2 / -1 は OOB、x=1 は未初期化要素になる。
fn e2e_e62_trap_bytes() -> Bytes {
  let target : Array[Int32] = [0x41, 0x01] // () -> i32 = 1
  let f : Array[Int32] = [0x20, 0x00, 0x11, 0x00, 0x00] // x; call_indirect type=0 table=0
  e2e_module_indirect(
    [([], [0x7F]), ([0x7F], [0x7F])],
    [0, 1],
    [("f", 1)],
    [([0], target), ([0], f)],
    Some(e2e_tables_funcref([2])),
    None,
    Some(e2e_elem_segments([e2e_elem_active_entry(0, 0, [0])])),
    None,
    [],
  )
}

///|
/// E62-indirect-trap-mismatch: func 0 は type 0 = (i64)->i64、caller f は
/// type 1 = (i32)->i32 で、table 0 の index 0 に func 0 を置いて
/// `call_indirect type=1 table=0` する。実行時シグネチャ検査で trap する。
fn e2e_e62_mismatch_bytes() -> Bytes {
  let callee : Array[Int32] = [0x20, 0x00] // (i64) -> i64
  let f : Array[Int32] = [0x20, 0x00, 0x41, 0x00, 0x11, 0x01, 0x00]
  e2e_module_indirect(
    [([0x7E], [0x7E]), ([0x7F], [0x7F])],
    [0, 1],
    [("f", 1)],
    [([0], callee), ([0], f)],
    Some(e2e_tables_funcref([1])),
    None,
    Some(e2e_elem_segments([e2e_elem_active_entry(0, 0, [0])])),
    None,
    [],
  )
}

// ---------------------------------------------------------------------------
// SIMD S7b: v128 メモリの `_w2m_mem_data` 束縛と memory.grow 後の再読込（E63）。
//
// 当初は SSA IR に MemoryGrow が無かったため grow を Legacy フォールバックする
// callee 側に置いていたが、Phase 7-bulk で `memory.grow` も SSA 適格になったため、
// grow callee を含む E63 3 ケースは strict SSA（2 関数）へ更新した。SSA の caller が
// call/call_indirect 直後の `_w2m_mem_data = rt.mem.data` 再読込で新しいデータ配列を
// 読むこと、grow 前後で v128.load/v128.store が同じ意味を保つことを Node engine
// オラクルと native runner の値比較で検証する。
//
// E63-callfree-loop-v128: call を含まない v128 メモリループ（k1 相当の簡易版）。
//   v128.load と v128.store をループ内で行い、immutable な
//   `let _w2m_mem_data = rt.mem.data`（再読込なし）の生成コード契約も固定する。
// E63-grow-call-v128: 直接 call した callee が memory.grow し、caller が grow 後に
//   新しいページへ v128.store し、新ページと旧ページの v128.load をチェックサムへ
//   畳む（旧 data を掴んだままだと新ページの読み書きが不一致になる）。
// E63-grow-callee-v128: callee が memory.grow した後に新メモリ[0..3] へ scalar
//   store し、caller が call 直後の v128.load(0) でその値を読む（再読込検証。
//   旧 data のままだと grow 前の P1 が見えるため決定的に不一致）。
// E63-indirect-grow-v128: 同じ grow callee を call_indirect 経由で呼ぶ（間接呼び出し
//   後の再読込検証）。
// ---------------------------------------------------------------------------

///|
/// E63: v128 定数（i32x4 lanes を little-endian 16B で積む: `0xFD 0x0C` + 16B）。
fn e2e_e63_v128_const(b : Array[Int32], lanes : Array[Int32]) -> Unit {
  b.append([0xFD, 0x0C])
  for lane in lanes {
    b.append(e2e_le32(lane))
  }
}

///|
/// E63: call-free ループの初期データ（64B）。i 番目の 16B ブロックの
/// i32x4 lanes は [10+i, 100+i, 1000+i, 10000+i]（LE）。
fn e2e_e63_loop_data() -> Array[Int32] {
  let d : Array[Int32] = []
  for i = 0; i < 4; i = i + 1 {
    d.append(e2e_le32(10 + i))
    d.append(e2e_le32(100 + i))
    d.append(e2e_le32(1000 + i))
    d.append(e2e_le32(10000 + i))
  }
  d
}

///|
/// E63: call-free v128 メモリループ（k1 相当の簡易版）。
/// f(n, src, dst) -> i32。i = 0..n-1 で
///   v128.store(dst + i*16, v128.load(src + i*16))
///   acc = acc*3 + i64.extend_i32_u(extract_lane 0 (v128.load(src + i*16)))
/// を行い、ループ後に acc = acc*3 + lane2(v128.load(dst)) を畳んで i32 で返す。
/// params 0..2 = n/src/dst、locals 3 = i (i32)、4 = acc (i64)。
fn e2e_e63_callfree_loop_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  b.append([0x21, 0x04])
  e2e_i32_const(b, 0)
  b.append([0x21, 0x03])
  // block { loop { if i >= n { br 1 } ... } }
  b.append([0x02, 0x40, 0x03, 0x40])
  b.append([0x20, 0x03, 0x20, 0x00, 0x4E, 0x0D, 0x01])
  // v128.store(dst + i*16, v128.load(src + i*16))
  b.append([0x20, 0x02, 0x20, 0x03])
  e2e_i32_const(b, 4)
  b.append([0x74, 0x6A]) // i32.shl; i32.add
  b.append([0x20, 0x01, 0x20, 0x03])
  e2e_i32_const(b, 4)
  b.append([0x74, 0x6A])
  b.append([0xFD, 0x00, 0x00, 0x00]) // v128.load align=0 offset=0
  b.append([0xFD, 0x0B, 0x00, 0x00]) // v128.store align=0 offset=0
  // acc = acc*3 + extend_i32_u(extract_lane 0 (v128.load(src + i*16)))
  b.append([0x20, 0x04])
  e2e_i64_const(b, 3L)
  b.push(0x7E) // i64.mul
  b.append([0x20, 0x01, 0x20, 0x03])
  e2e_i32_const(b, 4)
  b.append([
    0x74, 0x6A, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, 0xAD, 0x7C, 0x21, 0x04,
  ])
  // i += 1; br 0
  b.append([0x20, 0x03])
  e2e_i32_const(b, 1)
  b.append([0x6A, 0x21, 0x03, 0x0C, 0x00])
  b.append([0x0B, 0x0B]) // end loop; end block
  // acc = acc*3 + extend_i32_u(extract_lane 2 (v128.load(dst)))
  b.append([0x20, 0x04])
  e2e_i64_const(b, 3L)
  b.push(0x7E)
  b.append([
    0x20, 0x02, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x02, 0xAD, 0x7C, 0x21, 0x04,
  ])
  b.append([0x20, 0x04, 0xA7]) // local.get 4; i32.wrap_i64
  b
}

///|
/// E63: v128 パターン P1 = i32x4 [0x11111111, 0x22222222, 0x33333333, 0x44444444]。
fn e2e_e63_p1() -> Array[Int32] {
  [0x11111111, 0x22222222, 0x33333333, 0x44444444]
}

///|
/// E63: v128 パターン P2 = i32x4 [0xDEADBEEF, 0xCAFEBABE, 0x01020304, 0x05060708]。
fn e2e_e63_p2() -> Array[Int32] {
  [0xDEADBEEF, 0xCAFEBABE, 0x01020304, 0x05060708]
}

///|
/// E63: `acc = acc*131 + i64.extend_i32_u(extract_lane lane (v128.load(addr + offset)))`
/// を `lanes` の各 lane について積む。
fn e2e_e63_fold_load_lanes(
  b : Array[Int32],
  acc_local : Int32,
  addr : Int32,
  offset : Int32,
  lanes : Array[Int32],
) -> Unit {
  for lane in lanes {
    b.append([0x20, acc_local])
    e2e_i64_const(b, 131L)
    b.push(0x7E) // i64.mul
    e2e_e48_load(b, addr, 0, offset)
    e2e_e48_extract(b, lane)
    b.push(0xAD) // i64.extend_i32_u
    b.push(0x7C) // i64.add
    b.append([0x21, acc_local])
  }
}

///|
/// E63: grow callee（delta: i32 -> i32、`memory.grow(delta)` の旧ページ数を返す）。
fn e2e_e63_grow_body() -> Array[Int32] {
  [0x20, 0x00, 0x40, 0x00] // local.get 0; memory.grow 0
}

///|
/// E63: grow + scalar store callee（delta: i32, val: i32 -> ()）。
/// `memory.grow(delta); drop; i32.store(addr=0, val)`。
fn e2e_e63_grow_write_body() -> Array[Int32] {
  let b : Array[Int32] = [0x20, 0x00, 0x40, 0x00, 0x1A] // local.get 0; memory.grow 0; drop
  e2e_i32_const(b, 0)
  b.append([0x20, 0x01, 0x36, 0x02, 0x00]) // local.get 1; i32.store align=2 offset=0
  b
}

///|
/// E63: 直接 call 版 caller（() -> i64、local 0 = i64 acc）。
/// - grow 前に v128.store(0, P1)
/// - acc = i64.extend_i32_u(grow(1))（旧ページ数 = 1）
/// - call 直後の再読込後、新ページ（offset 65536）へ P2 を v128.store し、
///   その 4 lane を畳む（新メモリを読む/書く）
/// - 旧ページの lane 0/1 を畳む（grow でコピーされた P1 が残ることを確認）
fn e2e_e63_grow_call_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 0)
  e2e_e63_v128_const(b, e2e_e63_p1())
  e2e_e48_store(b, 0, 0)
  e2e_i32_const(b, 1)
  b.append([0x10, 0x00, 0xAD, 0x21, 0x00]) // call grow(1); i64.extend_i32_u; local.set 0
  e2e_i32_const(b, 0)
  e2e_e63_v128_const(b, e2e_e63_p2())
  e2e_e48_store(b, 0, 65536)
  e2e_e63_fold_load_lanes(b, 0, 0, 65536, [0, 1, 2, 3])
  e2e_e63_fold_load_lanes(b, 0, 0, 0, [0, 1])
  b.append([0x20, 0x00])
  b
}

///|
/// E63: grow + scalar store callee を直接呼ぶ caller（() -> i64、local 0 = acc）。
/// - grow 前に v128.store(0, P1)
/// - grow_write(1, 0x55667788) を呼ぶ（0 結果 call）
/// - call 直後の再読込後、v128.load(0) の 4 lane を畳む（callee が新しいデータの
///   バイト 0..3 を 0x55667788 にした値 + grow でコピーされた P1 の残り lane）
/// - 新ページ（offset 65536）へ P2 を v128.store し、その 4 lane を畳む
fn e2e_e63_grow_callee_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  b.append([0x21, 0x00])
  e2e_i32_const(b, 0)
  e2e_e63_v128_const(b, e2e_e63_p1())
  e2e_e48_store(b, 0, 0)
  e2e_i32_const(b, 1)
  e2e_i32_const(b, 0x55667788)
  b.append([0x10, 0x00]) // call grow_write(1, 0x55667788)
  e2e_e63_fold_load_lanes(b, 0, 0, 0, [0, 1, 2, 3])
  e2e_i32_const(b, 0)
  e2e_e63_v128_const(b, e2e_e63_p2())
  e2e_e48_store(b, 0, 65536)
  e2e_e63_fold_load_lanes(b, 0, 0, 65536, [0, 1, 2, 3])
  b.append([0x20, 0x00])
  b
}

///|
/// E63: 同じ grow_write callee を call_indirect（type 0 table 0、index 0）で呼ぶ
/// caller（() -> i64、local 0 = acc）。値と命令列は E63-grow-callee-v128 と同じで、
/// 間接呼び出し後の再読込を検証する。
fn e2e_e63_indirect_grow_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i64_const(b, 0L)
  b.append([0x21, 0x00])
  e2e_i32_const(b, 0)
  e2e_e63_v128_const(b, e2e_e63_p1())
  e2e_e48_store(b, 0, 0)
  e2e_i32_const(b, 1)
  e2e_i32_const(b, 0x55667788)
  e2e_i32_const(b, 0)
  b.append([0x11, 0x00, 0x00]) // call_indirect type=0 table=0
  e2e_e63_fold_load_lanes(b, 0, 0, 0, [0, 1, 2, 3])
  e2e_i32_const(b, 0)
  e2e_e63_v128_const(b, e2e_e63_p2())
  e2e_e48_store(b, 0, 65536)
  e2e_e63_fold_load_lanes(b, 0, 0, 65536, [0, 1, 2, 3])
  b.append([0x20, 0x00])
  b
}

///|
/// E63-callfree-loop-v128: memory 1 page、data=64B（4 ブロック）、f(n, src, dst) -> i32。
fn e2e_e63_callfree_loop_bytes() -> Bytes {
  e2e_module_mem(
    [0x7F, 0x7F, 0x7F],
    [0x7F],
    [2, 1, 0x7F, 1, 0x7E],
    e2e_e63_callfree_loop_body(),
    1,
    None,
    [(0, e2e_e63_loop_data())],
  )
}

///|
/// E63-grow-call-v128: func 0 = grow(delta)->i32（Legacy フォールバック）、
/// func 1 = f()->i64（SSA caller）。
fn e2e_e63_grow_call_bytes() -> Bytes {
  e2e_module_calls(
    [([0x7F], [0x7F]), ([], [0x7E])],
    [0, 1],
    [("f", 1)],
    [([0], e2e_e63_grow_body()), ([1, 1, 0x7E], e2e_e63_grow_call_body())],
    None,
    Some(1),
    [],
  )
}

///|
/// E63-grow-callee-v128: func 0 = grow_write(delta,val)->()（Legacy フォールバック）、
/// func 1 = f()->i64（SSA caller）。
fn e2e_e63_grow_callee_bytes() -> Bytes {
  e2e_module_calls(
    [([0x7F, 0x7F], []), ([], [0x7E])],
    [0, 1],
    [("f", 1)],
    [
      ([0], e2e_e63_grow_write_body()),
      ([1, 1, 0x7E], e2e_e63_grow_callee_body()),
    ],
    None,
    Some(1),
    [],
  )
}

///|
/// E63-indirect-grow-v128: table 0 の index 0 に func 0（grow_write）、caller f は
/// call_indirect type=0 table=0。memory 1 page。
fn e2e_e63_indirect_grow_bytes() -> Bytes {
  e2e_module_indirect(
    [([0x7F, 0x7F], []), ([], [0x7E])],
    [0, 1],
    [("f", 1)],
    [
      ([0], e2e_e63_grow_write_body()),
      ([1, 1, 0x7E], e2e_e63_indirect_grow_body()),
    ],
    Some(e2e_tables_funcref([1])),
    None,
    Some(e2e_elem_segments([e2e_elem_active_entry(0, 0, [0])])),
    Some(1),
    [],
  )
}

///|
/// E64: passive data segment 0 のバイト列（1..10）。
fn e2e_e64_passive_data() -> Array[Int32] {
  [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
}

///|
/// E64-bulk-init-fill-copy: memory.init（passive data 0）→ data.drop →
/// memory.fill → 重なりあり memory.copy → i32.load×3 → memory.size/grow/size
/// を i32 の和で返す。重なりコピーは memmove 意味論（dst=102, src=100, len=8）
/// を確認する。
fn e2e_e64_bulk_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // memory.init dst=100 src=0 len=10
  e2e_i32_const(b, 100)
  e2e_i32_const(b, 0)
  e2e_i32_const(b, 10)
  b.append([0xFC, 0x08, 0x00, 0x00])
  // data.drop 0
  b.append([0xFC, 0x09, 0x00])
  // memory.fill dst=200 val=0xAB len=4
  e2e_i32_const(b, 200)
  e2e_i32_const(b, 0xAB)
  e2e_i32_const(b, 4)
  b.append([0xFC, 0x0B, 0x00])
  // memory.copy dst=102 src=100 len=8（重なりコピー）
  e2e_i32_const(b, 102)
  e2e_i32_const(b, 100)
  e2e_i32_const(b, 8)
  b.append([0xFC, 0x0A, 0x00, 0x00])
  // load(100) + load(102) + load(200)
  e2e_i32_const(b, 100)
  b.append([0x28, 0x02, 0x00])
  e2e_i32_const(b, 102)
  b.append([0x28, 0x02, 0x00])
  b.push(0x6A)
  e2e_i32_const(b, 200)
  b.append([0x28, 0x02, 0x00])
  b.push(0x6A)
  // + memory.size(1) + grow(1) の旧 pages(1) + grow 後の memory.size(2)
  b.append([0x3F, 0x00])
  b.push(0x6A)
  e2e_i32_const(b, 1)
  b.append([0x40, 0x00])
  b.push(0x6A)
  b.append([0x3F, 0x00])
  b.push(0x6A)
  b
}

///|
fn e2e_e64_bulk_bytes() -> Bytes {
  e2e_module_bulk([], [0x7F], [0], e2e_e64_bulk_body(), 1, None, [
    e2e_e64_passive_data(),
  ])
}

///|
/// E64-bulk-init-oob-trap: data 長 10 に対し src=9 len=2 で memory.init。
fn e2e_e64_init_oob_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 0)
  e2e_i32_const(b, 9)
  e2e_i32_const(b, 2)
  b.append([0xFC, 0x08, 0x00, 0x00])
  e2e_i32_const(b, 0)
  b
}

///|
fn e2e_e64_init_oob_bytes() -> Bytes {
  e2e_module_bulk([], [0x7F], [0], e2e_e64_init_oob_body(), 1, None, [
    e2e_e64_passive_data(),
  ])
}

///|
/// E64-bulk-data-drop-trap: data.drop 後の memory.init（len=1）は OOB trap。
fn e2e_e64_data_drop_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.append([0xFC, 0x09, 0x00])
  e2e_i32_const(b, 0)
  e2e_i32_const(b, 0)
  e2e_i32_const(b, 1)
  b.append([0xFC, 0x08, 0x00, 0x00])
  e2e_i32_const(b, 0)
  b
}

///|
fn e2e_e64_data_drop_bytes() -> Bytes {
  e2e_module_bulk([], [0x7F], [0], e2e_e64_data_drop_body(), 1, None, [
    e2e_e64_passive_data(),
  ])
}

///|
/// E64-bulk-copy-boundary: 最終 4 バイトへの fill、重なりなし 4B copy、
/// 末尾ちょうど（65536）での長さ 0 の copy/fill が成功する境界。
fn e2e_e64_copy_boundary_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // fill [65532, 65536) = 0x5A
  e2e_i32_const(b, 65532)
  e2e_i32_const(b, 0x5A)
  e2e_i32_const(b, 4)
  b.append([0xFC, 0x0B, 0x00])
  // copy 60000 <- 65532 len 4
  e2e_i32_const(b, 60000)
  e2e_i32_const(b, 65532)
  e2e_i32_const(b, 4)
  b.append([0xFC, 0x0A, 0x00, 0x00])
  // 長さ 0 の copy（dst=src=65536）
  e2e_i32_const(b, 65536)
  e2e_i32_const(b, 65536)
  e2e_i32_const(b, 0)
  b.append([0xFC, 0x0A, 0x00, 0x00])
  // 長さ 0 の fill（dst=65536）
  e2e_i32_const(b, 65536)
  e2e_i32_const(b, 1)
  e2e_i32_const(b, 0)
  b.append([0xFC, 0x0B, 0x00])
  // load(60000) + load(65532)
  e2e_i32_const(b, 60000)
  b.append([0x28, 0x02, 0x00])
  e2e_i32_const(b, 65532)
  b.append([0x28, 0x02, 0x00])
  b.push(0x6A)
  b
}

///|
fn e2e_e64_copy_boundary_bytes() -> Bytes {
  e2e_module_bulk([], [0x7F], [0], e2e_e64_copy_boundary_body(), 1, None, [])
}

///|
/// E64-bulk-copy-oob-trap: dst=65535 len=2 は 1 ページを 1B 超える。
fn e2e_e64_copy_oob_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 65535)
  e2e_i32_const(b, 0)
  e2e_i32_const(b, 2)
  b.append([0xFC, 0x0A, 0x00, 0x00])
  e2e_i32_const(b, 0)
  b
}

///|
fn e2e_e64_copy_oob_bytes() -> Bytes {
  e2e_module_bulk([], [0x7F], [0], e2e_e64_copy_oob_body(), 1, None, [])
}

///|
/// E64-grow-v128-reload: 同一関数で memory.grow(1) した後、新ページ（65536）へ
/// v128.store → v128.load し lane0 を返す。data 束縛の再読込が無ければ旧配列を
/// 参照して失敗する。
fn e2e_e64_grow_v128_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 1)
  b.append([0x40, 0x00, 0x1A]) // memory.grow 0; drop
  e2e_i32_const(b, 65536)
  e2e_e63_v128_const(b, [42, 0, 0, 0])
  e2e_e48_store(b, 4, 0)
  e2e_e48_load(b, 65536, 4, 0)
  e2e_e48_extract(b, 0)
  b
}

///|
fn e2e_e64_grow_v128_bytes() -> Bytes {
  e2e_module_bulk([], [0x7F], [0], e2e_e64_grow_v128_body(), 1, Some(2), [])
}

///|
/// E64-grow-fail: min=max=1 で memory.grow(1) は失敗し -1 を返す。
fn e2e_e64_grow_fail_bytes() -> Bytes {
  let b : Array[Int32] = []
  e2e_i32_const(b, 1)
  b.append([0x40, 0x00])
  e2e_module_bulk([], [0x7F], [0], b, 1, Some(1), [])
}

///|
/// E65: 参照型命令（ref.null funcref/externref と ref.is_null）。f() = 1 + 1 = 2。
fn e2e_e65_ref_body() -> Array[Int32] {
  [
    0xD0, 0x70, 0xD1, // ref.null func; ref.is_null -> 1
     0xD0, 0x6F, 0xD1, // ref.null extern; ref.is_null -> 1
     0x6A, // add -> 2
  ]
}

///|
fn e2e_e65_ref_bytes() -> Bytes {
  e2e_module([], [0x7F], [0], e2e_e65_ref_body())
}

///|
/// E65: table.get/ref.is_null/table.set/table.size/table.grow/table.fill/
/// table.copy と call_indirect を組み合わせる。table は min=2 max=4。
/// 初期 [null,null]。get(0) で null 確認 (1)、set 0=f0, 1=f1、size=2、
/// grow(null,2)->2、size=4、fill(1,f1,2) → [f0,f1,f1,null]、
/// copy(2,0,2) → [f0,f1,f0,f1]、call_indirect 結果 10+20+10+20=60。
/// 合計 = 1 + 2 + 2 + 4 + 60 = 69 (0x45)。
fn e2e_e65_table_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // 1: table.get(0) は null。
  e2e_i32_const(b, 0)
  b.append([0x25, 0x00, 0xD1])
  // table.set(0, ref.func 0), table.set(1, ref.func 1)
  e2e_i32_const(b, 0)
  b.append([0xD2, 0x00, 0x26, 0x00])
  e2e_i32_const(b, 1)
  b.append([0xD2, 0x01, 0x26, 0x00])
  // 2: table.size -> 2
  b.append([0xFC, 0x10, 0x00])
  // 2: table.grow(init=null, delta=2) -> 旧サイズ 2
  b.append([0xD0, 0x70])
  e2e_i32_const(b, 2)
  b.append([0xFC, 0x0F, 0x00])
  // 4: table.size -> 4
  b.append([0xFC, 0x10, 0x00])
  // table.fill(dst=1, val=ref.func 1, len=2)
  e2e_i32_const(b, 1)
  b.append([0xD2, 0x01])
  e2e_i32_const(b, 2)
  b.append([0xFC, 0x11, 0x00])
  // table.copy(dst=2, src=0, len=2)
  e2e_i32_const(b, 2)
  e2e_i32_const(b, 0)
  e2e_i32_const(b, 2)
  b.append([0xFC, 0x0E, 0x00, 0x00])
  // call_indirect(0..3) の結果を加算（10+20+10+20=60）。
  for idx in [0, 1, 2, 3] {
    e2e_i32_const(b, idx)
    b.append([0x11, 0x00, 0x00, 0x6A])
  }
  // 残りのスタック [1,2,2,64] を 3 回 add して 69。
  b.append([0x6A, 0x6A, 0x6A])
  b
}

///|
fn e2e_e65_table_bytes() -> Bytes {
  let table : Array[Int32] = [1, 0x70, 0x01, 2, 4]
  // funcs 0,1 を ref.func で参照するため declarative elem で宣言する。
  let elem : Array[Int32] = [1, 0x03, 0x00, 2, 0, 1]
  e2e_module_indirect(
    [([], [0x7F])],
    [0, 0, 0],
    [("f", 2)],
    [([0], [0x41, 0x0A]), ([0], [0x41, 0x14]), ([0], e2e_e65_table_body())],
    Some(table),
    None,
    Some(elem),
    None,
    [],
  )
}

///|
/// E65: table.init（passive elem 0 の funcs [0,1] を table[1..2] へ）→
/// call_indirect(1)+call_indirect(2) = 5+7 = 12 → elem.drop。
fn e2e_e65_table_init_body() -> Array[Int32] {
  let b : Array[Int32] = []
  e2e_i32_const(b, 1)
  e2e_i32_const(b, 0)
  e2e_i32_const(b, 2)
  b.append([0xFC, 0x0C, 0x00, 0x00])
  e2e_i32_const(b, 1)
  b.append([0x11, 0x00, 0x00])
  e2e_i32_const(b, 2)
  b.append([0x11, 0x00, 0x00, 0x6A])
  b.append([0xFC, 0x0D, 0x00])
  b
}

///|
fn e2e_e65_table_init_bytes() -> Bytes {
  let table : Array[Int32] = [1, 0x70, 0x00, 4]
  // 1 passive elem segment（flags=1, elemkind=0, count=2, funcs [0,1]）。
  let elem : Array[Int32] = [1, 0x01, 0x00, 2, 0, 1]
  e2e_module_indirect(
    [([], [0x7F])],
    [0, 0, 0],
    [("f", 2)],
    [([0], [0x41, 0x05]), ([0], [0x41, 0x07]), ([0], e2e_e65_table_init_body())],
    Some(table),
    None,
    Some(elem),
    None,
    [],
  )
}

///|
/// E65: elem.drop 後の table.init は dropped segment（長さ 0）への書き込みで
/// OOB trap になる。
fn e2e_e65_elem_drop_trap_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.append([0xFC, 0x0D, 0x00])
  e2e_i32_const(b, 0)
  e2e_i32_const(b, 0)
  e2e_i32_const(b, 1)
  b.append([0xFC, 0x0C, 0x00, 0x00])
  e2e_i32_const(b, 0)
  b
}

///|
fn e2e_e65_elem_drop_trap_bytes() -> Bytes {
  let table : Array[Int32] = [1, 0x70, 0x00, 4]
  // 定義関数は 1 個（index 0）なので、passive elem は func 0 のみを含む。
  let elem : Array[Int32] = [1, 0x01, 0x00, 1, 0]
  e2e_module_indirect(
    [([], [0x7F])],
    [0],
    [("f", 0)],
    [([0], e2e_e65_elem_drop_trap_body())],
    Some(table),
    None,
    Some(elem),
    None,
    [],
  )
}

///|
/// E65: table.get の OOB trap（table min=1、index=5）。
fn e2e_e65_table_get_oob_bytes() -> Bytes {
  let b : Array[Int32] = []
  e2e_i32_const(b, 5)
  // table.get の funcref 結果を i32 へ変換してから返す（OOB trap は get 時点）。
  b.append([0x25, 0x00, 0xD1])
  e2e_module_indirect(
    [([], [0x7F])],
    [0],
    [("f", 0)],
    [([0], b)],
    Some([1, 0x70, 0x00, 1]),
    None,
    None,
    None,
    [],
  )
}

///|
/// E65: table.set の OOB trap（index=1、table min=1）。
fn e2e_e65_table_set_oob_bytes() -> Bytes {
  let b : Array[Int32] = []
  e2e_i32_const(b, 1)
  b.append([0xD0, 0x70, 0x26, 0x00])
  e2e_i32_const(b, 0)
  e2e_module_indirect(
    [([], [0x7F])],
    [0],
    [("f", 0)],
    [([0], b)],
    Some([1, 0x70, 0x00, 1]),
    None,
    None,
    None,
    [],
  )
}

///|
/// E65: table.fill の OOB trap（dst=1 len=1、table min=1）。
fn e2e_e65_table_fill_oob_bytes() -> Bytes {
  let b : Array[Int32] = []
  e2e_i32_const(b, 1)
  b.append([0xD0, 0x70])
  e2e_i32_const(b, 1)
  b.append([0xFC, 0x11, 0x00])
  e2e_i32_const(b, 0)
  e2e_module_indirect(
    [([], [0x7F])],
    [0],
    [("f", 0)],
    [([0], b)],
    Some([1, 0x70, 0x00, 1]),
    None,
    None,
    None,
    [],
  )
}

///|
/// E65: table.grow は max=1 の table で失敗し -1 を返す（trap しない）。
fn e2e_e65_table_grow_fail_bytes() -> Bytes {
  let b : Array[Int32] = []
  b.append([0xD0, 0x70])
  e2e_i32_const(b, 1)
  b.append([0xFC, 0x0F, 0x00])
  e2e_module_indirect(
    [([], [0x7F])],
    [0],
    [("f", 0)],
    [([0], b)],
    Some([1, 0x70, 0x01, 1, 1]),
    None,
    None,
    None,
    [],
  )
}

///|
/// E66: 多値結果の直接 call。func0(i32)->(i32,i32) は (x+1, x*2)、
/// func1 f()->i32 は func0(10) の和 = 11+20 = 31。
fn e2e_e66_multi_call_direct_bytes() -> Bytes {
  let callee : Array[Int32] = [
    0x20, 0x00, 0x41, 0x01, 0x6A, // x+1
     0x20, 0x00, 0x41, 0x02, 0x6C, // x*2
  ]
  let caller : Array[Int32] = [
    0x41, 0x0A, 0x10, 0x00, 0x6A, // 10; call 0; add
  ]
  e2e_module_calls(
    [([0x7F], [0x7F, 0x7F]), ([], [0x7F])],
    [0, 1],
    [("f", 1)],
    [([0], callee), ([0], caller)],
    None,
    None,
    [],
  )
}

///|
/// E66: 多値結果の call_indirect。func0()->(i32,i32) は (3,4)、
/// func1 f()->i32 は call_indirect type0 の和 = 7。
fn e2e_e66_multi_call_indirect_bytes() -> Bytes {
  let callee : Array[Int32] = [0x41, 0x03, 0x41, 0x04]
  let caller : Array[Int32] = [
    0x41, 0x00, 0x11, 0x00, 0x00, 0x6A, // 0; call_indirect type0 table0; add
  ]
  e2e_module_indirect(
    [([], [0x7F, 0x7F]), ([], [0x7F])],
    [0, 1],
    [("f", 1)],
    [([0], callee), ([0], caller)],
    Some(e2e_tables_funcref([1])),
    None,
    Some(e2e_elem_segments([e2e_elem_active_entry(0, 0, [0])])),
    None,
    [],
  )
}

///|
/// E66: 多値 call の片方だけ使用。func0()->(i32,i32) は (5,6)、
/// func0 の結果を drop して先頭 5 を返す（コード生成は `let (v_1, _)`）。
fn e2e_e66_multi_partial_drop_bytes() -> Bytes {
  let callee : Array[Int32] = [0x41, 0x05, 0x41, 0x06]
  let caller : Array[Int32] = [0x10, 0x00, 0x1A] // call 0; drop
  e2e_module_calls(
    [([], [0x7F, 0x7F]), ([], [0x7F])],
    [0, 1],
    [("f", 1)],
    [([0], callee), ([0], caller)],
    None,
    None,
    [],
  )
}

///|
// Phase 8: atomic 67 命令（E67）の fixture。
// 67 命令を 4 ケース（load/store 14・RMW 42・cmpxchg 7・wait/notify/fence 4）に
// 分け、shared memory 上の実行を Node engine オラクルと比較する。trap は
// 整列違反と OOB の 2 ケース、unshared memory 上の atomic は 1 ケースで確認する。
// ---------------------------------------------------------------------------

///|
fn e2e_a8_i32_const(v : Int32) -> Array[Int32] {
  let out : Array[Int32] = [0x41]
  out.append(e2e_sleb64(v.to_int64()))
  out
}

///|
fn e2e_a8_i64_const(v : Int64) -> Array[Int32] {
  let out : Array[Int32] = [0x42]
  out.append(e2e_sleb64(v))
  out
}

///|
fn e2e_a8_push_val(b : Array[Int32], is_i64 : Bool, v : Int64) -> Unit {
  if is_i64 {
    b.append(e2e_a8_i64_const(v))
  } else {
    b.append(e2e_a8_i32_const(v.to_int()))
  }
}

///|
fn e2e_a8_memarg(b : Array[Int32], align : Int32, offset : Int32) -> Unit {
  b.push(align)
  b.append(e2e_uleb(offset))
}

///|
/// 7 shape の自然アラインメント指数（AtomicI32, AtomicI64, AtomicI32_8U,
/// AtomicI32_16U, AtomicI64_8U, AtomicI64_16U, AtomicI64_32U）。
fn e2e_a8_aligns() -> Array[Int32] {
  [2, 3, 0, 1, 0, 1, 2]
}

///|
fn e2e_a8_is_i64() -> Array[Bool] {
  [false, true, false, false, true, true, true]
}

///|
/// ローカル 0（i64 accumulator）へ、直前にスタックへ積まれた i32/i64 値を
/// 加算して戻す。i32 は i64.extend_i32_u（0xAD）でゼロ拡張する。
fn e2e_a8_acc_end(b : Array[Int32], is_i64 : Bool) -> Unit {
  if !is_i64 {
    b.push(0xAD)
  }
  b.append([0x7C, 0x21, 0x00]) // i64.add; local.set 0
}

///|
/// E67-atomic-load-store: shared memory（min=1, max=4）で 7 atomic load と
/// 7 atomic store を実行し、初期 load + store 後 load を i64 へ累積する。
/// data は offset 0 の 64 バイトパターン。全命令 addr = i*8、memarg offset=8
/// （実効アドレス 8..56 は 8 の倍数で全幅の自然アラインメント）。
fn e2e_e67_load_store_bytes() -> Bytes {
  let aligns = e2e_a8_aligns()
  let is_i64 = e2e_a8_is_i64()
  let body : Array[Int32] = []
  body.append([0x42, 0x00, 0x21, 0x00]) // i64.const 0; local.set 0
  for i = 0; i < 7; i = i + 1 {
    let addr = i * 8
    let align = aligns[i]
    // load initial -> acc
    body.append([0x20, 0x00])
    body.append(e2e_a8_i32_const(addr))
    body.append([0xFE, 0x10 + i])
    e2e_a8_memarg(body, align, 8)
    e2e_a8_acc_end(body, is_i64[i])
    // atomic store new value
    body.append(e2e_a8_i32_const(addr))
    e2e_a8_push_val(body, is_i64[i], 0x1122334455667788L)
    body.append([0xFE, 0x17 + i])
    e2e_a8_memarg(body, align, 8)
    // load back -> acc
    body.append([0x20, 0x00])
    body.append(e2e_a8_i32_const(addr))
    body.append([0xFE, 0x10 + i])
    e2e_a8_memarg(body, align, 8)
    e2e_a8_acc_end(body, is_i64[i])
  }
  body.append([0x20, 0x00])
  let data : Array[Int32] = []
  for j = 0; j < 64; j = j + 1 {
    data.push((j * 7 + 3) & 0xFF)
  }
  e2e_module_mem_shared([], [0x7E], [1, 1, 0x7E], body, 1, 4, [(0, data)])
}

///|
/// E67-atomic-rmw: shared memory 上で 42 RMW（add/sub/and/or/xor/xchg × 7 形状）
/// を実行し、各命令の旧値と直後の atomic load の新値（shape の結果型）を
/// i64 へ累積する。shape i / 演算 j は実効アドレス i*32 + j*8（すべて 8 の
/// 倍数）。data は offset 0 の 256 バイトパターン。
fn e2e_e67_rmw_bytes() -> Bytes {
  let aligns = e2e_a8_aligns()
  let is_i64 = e2e_a8_is_i64()
  let bases : Array[Int32] = [0x1E, 0x25, 0x2C, 0x33, 0x3A, 0x41]
  let body : Array[Int32] = []
  body.append([0x42, 0x00, 0x21, 0x00])
  for i = 0; i < 7; i = i + 1 {
    for j, base in bases {
      let addr = i * 32 + j * 8
      let align = aligns[i]
      // old value -> acc
      body.append([0x20, 0x00])
      body.append(e2e_a8_i32_const(addr))
      e2e_a8_push_val(body, is_i64[i], 0x0102030405060708L)
      body.append([0xFE, base + i])
      e2e_a8_memarg(body, align, 0)
      e2e_a8_acc_end(body, is_i64[i])
      // new value -> acc
      body.append([0x20, 0x00])
      body.append(e2e_a8_i32_const(addr))
      body.append([0xFE, 0x10 + i])
      e2e_a8_memarg(body, align, 0)
      e2e_a8_acc_end(body, is_i64[i])
    }
  }
  body.append([0x20, 0x00])
  let data : Array[Int32] = []
  for j = 0; j < 256; j = j + 1 {
    data.push((j * 13 + 5) & 0xFF)
  }
  e2e_module_mem_shared([], [0x7E], [1, 1, 0x7E], body, 1, 4, [(0, data)])
}

///|
/// E67-atomic-cmpxchg: shared memory 上で 7 形状の cmpxchg をそれぞれ
/// 2 回（一致→置換、不一致→不変）実行し、戻り値と最終 load を i64 へ累積する。
/// 一致時の expected には sub-width 形状で上位ビットを立て、Runtime/Legacy の
/// マスク（expected & mask）と replacement の切り詰めを検証する。各形状の
/// 実効アドレスは i*16。
fn e2e_e67_cmpxchg_bytes() -> Bytes {
  let aligns = e2e_a8_aligns()
  let is_i64 = e2e_a8_is_i64()
  // (初期値 store, 一致 expected, replacement, 不一致 expected)
  let vals : Array[(Int64, Int64, Int64, Int64)] = [
    (0x11223344L, 0x11223344L, 0x55667788L, 0x11223345L),
    (
      0x1122334455667788L, 0x1122334455667788L, 0x0102030405060708L, 0x1122334455667789L,
    ),
    (0x44L, 0x144L, 0x1234L, 0x44L),
    (0x3344L, 0x13344L, 0x1234CCDDL, 0x3344L),
    (0x88L, 0x0000000100000088L, 0x1122334455667777L, 0x88L),
    (0x7788L, 0x0000000100007788L, 0x112233445566AABBL, 0x7788L),
    (0x55667788L, 0x0000000155667788L, 0x1234567811223344L, 0x55667788L),
  ]
  let body : Array[Int32] = []
  body.append([0x42, 0x00, 0x21, 0x00])
  for i = 0; i < 7; i = i + 1 {
    let addr = i * 16
    let align = aligns[i]
    let (init_v, match_e, repl, mismatch_e) = vals[i]
    // atomic store 初期値
    body.append(e2e_a8_i32_const(addr))
    e2e_a8_push_val(body, is_i64[i], init_v)
    body.append([0xFE, 0x17 + i])
    e2e_a8_memarg(body, align, 0)
    // 一致 cmpxchg -> acc
    body.append([0x20, 0x00])
    body.append(e2e_a8_i32_const(addr))
    e2e_a8_push_val(body, is_i64[i], match_e)
    e2e_a8_push_val(body, is_i64[i], repl)
    body.append([0xFE, 0x48 + i])
    e2e_a8_memarg(body, align, 0)
    e2e_a8_acc_end(body, is_i64[i])
    // 不一致 cmpxchg -> acc
    body.append([0x20, 0x00])
    body.append(e2e_a8_i32_const(addr))
    e2e_a8_push_val(body, is_i64[i], mismatch_e)
    e2e_a8_push_val(body, is_i64[i], repl)
    body.append([0xFE, 0x48 + i])
    e2e_a8_memarg(body, align, 0)
    e2e_a8_acc_end(body, is_i64[i])
    // 最終 load -> acc
    body.append([0x20, 0x00])
    body.append(e2e_a8_i32_const(addr))
    body.append([0xFE, 0x10 + i])
    e2e_a8_memarg(body, align, 0)
    e2e_a8_acc_end(body, is_i64[i])
  }
  body.append([0x20, 0x00])
  e2e_module_mem_shared([], [0x7E], [1, 1, 0x7E], body, 1, 4, [])
}

///|
/// E67-atomic-wait-notify-fence: shared memory 上で wait32/wait64 の
/// not-equal（1）と equal+timeout（2）、notify（0）、fence を実行し、戻り値の
/// 合計を返す。memory[0]=0x2A、memory[8]=0x2B を active data で初期化。
fn e2e_e67_wait_notify_bytes() -> Bytes {
  let body : Array[Int32] = []
  body.append([0x42, 0x00, 0x21, 0x00])
  // wait32 mismatch -> 1
  body.append([0x20, 0x00, 0x41, 0x00, 0x41, 0x2B])
  body.append([0x42])
  body.append(e2e_sleb64(1000L))
  body.append([0xFE, 0x01, 2, 0])
  e2e_a8_acc_end(body, false)
  // wait32 equal timeout -> 2
  body.append([0x20, 0x00, 0x41, 0x00, 0x41, 0x2A])
  body.append([0x42])
  body.append(e2e_sleb64(1000L))
  body.append([0xFE, 0x01, 2, 0])
  e2e_a8_acc_end(body, false)
  // wait64 mismatch -> 1 (addr=8, expected=0x2C)
  body.append([0x20, 0x00, 0x41, 0x08, 0x42, 0x2C])
  body.append([0x42])
  body.append(e2e_sleb64(1000L))
  body.append([0xFE, 0x02, 3, 0])
  e2e_a8_acc_end(body, false)
  // wait64 equal timeout -> 2 (addr=8, expected=0x2B)
  body.append([0x20, 0x00, 0x41, 0x08, 0x42, 0x2B])
  body.append([0x42])
  body.append(e2e_sleb64(1000L))
  body.append([0xFE, 0x02, 3, 0])
  e2e_a8_acc_end(body, false)
  // notify (addr=0, count=1) -> 0
  body.append([0x20, 0x00, 0x41, 0x00, 0x41, 0x01, 0xFE, 0x00, 2, 0])
  e2e_a8_acc_end(body, false)
  // fence
  body.append([0xFE, 0x03, 0x00])
  body.append([0x20, 0x00])
  let data : Array[Int32] = [
    0x2A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x2B, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00,
  ]
  e2e_module_mem_shared([], [0x7E], [1, 1, 0x7E], body, 1, 4, [(0, data)])
}

///|
/// E67-atomic-trap-unaligned: shared memory 上の i32.atomic.load を addr=2
/// （memarg align=2 は自然アラインメントで妥当だが実効アドレスが 4 の倍数で
/// ない）で実行し、runtime の整列 trap を Node オラクルと比較する。
fn e2e_e67_unaligned_trap_bytes() -> Bytes {
  e2e_module_mem_shared(
    [],
    [0x7F],
    [0],
    [
      0x41, 0x02, // i32.const 2
       0xFE, 0x10, 2, 0, // i32.atomic.load align=2 offset=0
       0x1A, // drop
       0x41, 0x00,
    ],
    1,
    4,
    [],
  )
}

///|
/// E67-atomic-trap-oob: shared memory（1 ページ）の範囲外 addr=65536 で
/// i32.atomic.load を実行し、OOB trap を Node オラクルと比較する。
fn e2e_e67_oob_trap_bytes() -> Bytes {
  let body : Array[Int32] = []
  body.append(e2e_a8_i32_const(65536))
  body.append([0xFE, 0x10, 2, 0, 0x1A, 0x41, 0x00])
  e2e_module_mem_shared([], [0x7F], [0], body, 1, 4, [])
}

///|
/// E67-atomic-unshared: unshared memory 上でも atomic load/store/rmw/
/// cmpxchg/notify/fence が動くこと（threads 仕様は shared を要求しない）を
/// Node オラクルと比較する。wait は unshared で Node が trap する既知差異が
/// あるため含めない。
fn e2e_e67_unshared_bytes() -> Bytes {
  let body : Array[Int32] = []
  body.append([0x42, 0x00, 0x21, 0x00])
  // i32.atomic.store(0, 0x11223344)
  body.append([0x41, 0x00, 0x41])
  body.append(e2e_sleb64(0x11223344L))
  body.append([0xFE, 0x17, 2, 0])
  // load -> acc
  body.append([0x20, 0x00, 0x41, 0x00, 0xFE, 0x10, 2, 0])
  e2e_a8_acc_end(body, false)
  // rmw.add(0, 0x11111111) old -> acc
  body.append([0x20, 0x00, 0x41, 0x00, 0x41])
  body.append(e2e_sleb64(0x11111111L))
  body.append([0xFE, 0x1E, 2, 0])
  e2e_a8_acc_end(body, false)
  // rmw8.xor_u(0, 0xFF) old -> acc
  body.append([0x20, 0x00, 0x41, 0x00])
  body.append(e2e_a8_i32_const(0xFF))
  body.append([0xFE, 0x3C, 0, 0])
  e2e_a8_acc_end(body, false)
  // load8_u -> acc
  body.append([0x20, 0x00, 0x41, 0x00, 0xFE, 0x12, 0, 0])
  e2e_a8_acc_end(body, false)
  // cmpxchg(0, expected=0x223344AA, repl=0x01020304) old -> acc
  body.append([0x20, 0x00, 0x41, 0x00, 0x41])
  body.append(e2e_sleb64(0x223344AAL))
  body.append([0x41])
  body.append(e2e_sleb64(0x01020304L))
  body.append([0xFE, 0x48, 2, 0])
  e2e_a8_acc_end(body, false)
  // load -> acc
  body.append([0x20, 0x00, 0x41, 0x00, 0xFE, 0x10, 2, 0])
  e2e_a8_acc_end(body, false)
  // i64.atomic.store(8, 0x1122334455667788)
  body.append([0x41, 0x08, 0x42])
  body.append(e2e_sleb64(0x1122334455667788L))
  body.append([0xFE, 0x18, 3, 0])
  // i64.atomic.rmw.xchg(8, 0x0102030405060708) old -> acc
  body.append([0x20, 0x00, 0x41, 0x08, 0x42])
  body.append(e2e_sleb64(0x0102030405060708L))
  body.append([0xFE, 0x42, 3, 0])
  e2e_a8_acc_end(body, true)
  // i64.atomic.load(8) -> acc
  body.append([0x20, 0x00, 0x41, 0x08, 0xFE, 0x11, 3, 0])
  e2e_a8_acc_end(body, true)
  // memory.atomic.notify(0, 1) -> 0
  body.append([0x20, 0x00, 0x41, 0x00, 0x41, 0x01, 0xFE, 0x00, 2, 0])
  e2e_a8_acc_end(body, false)
  body.append([0xFE, 0x03, 0x00])
  body.append([0x20, 0x00])
  e2e_module_mem([], [0x7E], [1, 1, 0x7E], body, 1, None, [])
}

///|
fn e2e_cases() -> Array[E2eCase] {
  [
    // E01: A03 の add。f(5, 7) = 12
    {
      id: "E01",
      fixture: "E01",
      title: "strict add (5 + 7 = 12)",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [0x20, 0, 0x20, 1, 0x6A]),
      mode: Strict,
      arg_specs: ["i32:0x00000005", "i32:0x00000007"],
      expected_status: "ok",
      expected_value: "i32:0x0000000c",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E02: A02 の const 42
    {
      id: "E02",
      fixture: "E02",
      title: "strict i32.const 42",
      bytes: e2e_module([], [0x7F], [0], [0x41, 0x2A]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x0000002a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E03: A07 の mul/add。f(5) = 5 * 5 + 7 = 32
    {
      id: "E03",
      fixture: "E03",
      title: "strict mul/add (5 * 5 + 7 = 32)",
      bytes: e2e_module([0x7F], [0x7F], [0], [
        0x20, 0, 0x41, 5, 0x6C, 0x41, 7, 0x6A,
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000005"],
      expected_status: "ok",
      expected_value: "i32:0x00000020",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E04: A11 の i64.const 5（Phase 4 で strict SSA の lower 対象になった）
    {
      id: "E04",
      fixture: "E04",
      title: "strict i64.const 5",
      bytes: e2e_module([], [0x7E], [0], [0x42, 5]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x0000000000000005",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E05: A12 の i64.const -1（bit 0xFFFF...F の保持。strict SSA で実行）
    {
      id: "E05",
      fixture: "E05",
      title: "strict i64.const -1 (all bits set)",
      bytes: e2e_module([], [0x7E], [0], [0x42, 0x7F]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xffffffffffffffff",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E06: A06 の 0 引数・0 戻り（OK:void）
    {
      id: "E06",
      fixture: "E06",
      title: "strict unit function (OK:void)",
      bytes: e2e_module([], [], [0], []),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "void",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E07: A01 の identity。f(42) = 42
    {
      id: "E07",
      fixture: "E07",
      title: "strict argument identity (42)",
      bytes: e2e_module([0x7F], [0x7F], [0], [0x20, 0]),
      mode: Strict,
      arg_specs: ["i32:0x0000002a"],
      expected_status: "ok",
      expected_value: "i32:0x0000002a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E08: A05 の早期 return。f(5) = 6（到達不能 const 42 は実行されない）
    {
      id: "E08",
      fixture: "E08",
      title: "strict early return (5 + 1 = 6)",
      bytes: e2e_module([0x7F], [0x7F], [0], [
        0x20, 0, 0x41, 1, 0x6A, 0x0F, 0x41, 0x2A,
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000005"],
      expected_status: "ok",
      expected_value: "i32:0x00000006",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E09: A08 の unreachable（trap:unreachable、exit 非ゼロ）
    {
      id: "E09",
      fixture: "E09",
      title: "strict unreachable traps",
      bytes: e2e_module([], [0x7F], [0], [0x00]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:unreachable",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E10 (strict 変種): Phase 4 で rem_s が SSA 対象になった。f() = 7 % 2 = 1。
    {
      id: "E10",
      fixture: "E10",
      title: "strict i32.rem_s (7 % 2 = 1)",
      bytes: e2e_module([], [0x7F], [0], [0x41, 7, 0x41, 2, 0x6F]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000001",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E10 (strict 拒否変種): 未対応命令の代表は i32.trunc_sat_f32_s
    // （Phase 6 のホワイトリスト外）。f() = { f32.const 0; trunc_sat; drop; 1 }
    // は i32.trunc_sat_f32_s@1 で不適格。
    {
      id: "E10-strict",
      fixture: "E10",
      title: "strict rejects i32.trunc_sat_f32_s (no generated output)",
      bytes: e2e_module([], [0x7F], [0], [
        0x43, 0x00, 0x00, 0x00, 0x00, 0xFC, 0x00, 0x1A, 0x41, 1,
      ]),
      mode: StrictReject,
      arg_specs: [],
      expected_status: "error",
      expected_value: "error",
      expected_ssa_functions: 0,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: Some("i32.trunc_sat_f32_s@1"),
    },
    // E10 (fallback 変種): 非 strict は Legacy 生成。飽和 trunc を drop して 1 を返す。
    {
      id: "E10-fallback",
      fixture: "E10",
      title: "non-strict fallback executes legacy trunc_sat (1)",
      bytes: e2e_module([], [0x7F], [0], [
        0x43, 0x00, 0x00, 0x00, 0x00, 0xFC, 0x00, 0x1A, 0x41, 1,
      ]),
      mode: Fallback,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000001",
      expected_ssa_functions: 0,
      expected_fallback: 1,
      expected_reason: Some("i32.trunc_sat_f32_s@1"),
      expected_error: None,
    },
    // E11: Phase 2a local.set + local.get。f(x) は local 1 経由の identity。
    {
      id: "E11",
      fixture: "E11",
      title: "strict local.set/local.get identity (42)",
      bytes: e2e_module([0x7F], [0x7F], [1, 1, 0x7F], [
        0x20, 0, 0x21, 1, 0x20, 1,
      ]),
      mode: Strict,
      arg_specs: ["i32:0x0000002a"],
      expected_status: "ok",
      expected_value: "i32:0x0000002a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E12: Phase 2a local.tee。f(x) = tee した値 + 再 get = 2 * x（21 → 42）。
    {
      id: "E12",
      fixture: "E12",
      title: "strict local.tee keeps the value (2 * 21 = 42)",
      bytes: e2e_module([0x7F], [0x7F], [1, 1, 0x7F], [
        0x20, 0, 0x22, 1, 0x20, 1, 0x6A,
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000015"],
      expected_status: "ok",
      expected_value: "i32:0x0000002a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E13: Phase 2a select。f(a, b, c) = select(a, b, c)、c=2（非 0 は真値）。
    // cond のテストは「== 1」ではなく「!= 0」であることを要求する（c=2）。
    {
      id: "E13",
      fixture: "E13",
      title: "strict select chooses the first operand for non-zero cond (7)",
      bytes: e2e_module([0x7F, 0x7F, 0x7F], [0x7F], [0], [
        0x20, 0, 0x20, 1, 0x20, 2, 0x1B,
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000007", "i32:0x00000009", "i32:0x00000002"],
      expected_status: "ok",
      expected_value: "i32:0x00000007",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E14: Phase 2a i32.div_s。(-7) / 2 = -3（0 方向への切り捨て）。
    {
      id: "E14",
      fixture: "E14",
      title: "strict i32.div_s (-7 / 2 = -3)",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [0x20, 0, 0x20, 1, 0x6D]),
      mode: Strict,
      arg_specs: ["i32:0xfffffff9", "i32:0x00000002"],
      expected_status: "ok",
      expected_value: "i32:0xfffffffd",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E15: Phase 2a i32.div_s のゼロ除算 trap（10 / 0）。
    {
      id: "E15",
      fixture: "E15",
      title: "strict i32.div_s by zero traps",
      bytes: e2e_module([0x7F], [0x7F], [0], [0x20, 0, 0x41, 0, 0x6D]),
      mode: Strict,
      arg_specs: ["i32:0x0000000a"],
      expected_status: "trap",
      expected_value: "trap:divide_by_zero",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E16: Phase 2a i64.div_s。(-7L) / 2L = -3L。
    {
      id: "E16",
      fixture: "E16",
      title: "strict i64.div_s (-7 / 2 = -3)",
      bytes: e2e_module([0x7E, 0x7E], [0x7E], [0], [0x20, 0, 0x20, 1, 0x7F]),
      mode: Strict,
      arg_specs: ["i64:0xfffffffffffffff9", "i64:0x0000000000000002"],
      expected_status: "ok",
      expected_value: "i64:0xfffffffffffffffd",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E17: Phase 3 値を返す if。f(c, a, b) = if c { a * 2 } else { b * 3 }。
    // c=1 は真（非 0）。then 枝の 5 * 2 = 10。
    {
      id: "E21",
      fixture: "E21",
      title: "strict value-returning if (then: 5 * 2 = 10)",
      bytes: e2e_module([0x7F, 0x7F, 0x7F], [0x7F], [0], [
        0x20, 0, // local.get c
         0x04, 0x7F, // if (result i32)
         0x20, 1, 0x41, 2, 0x6C, // a * 2
         0x05, // else
         0x20, 2, 0x41, 3, 0x6C, // b * 3
         0x0B, // end
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000001", "i32:0x00000005", "i32:0x00000007"],
      expected_status: "ok",
      expected_value: "i32:0x0000000a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E18: Phase 3 block 脱出。f(x) = block (result i32) { br 0 (x+1); 99 }。
    // br 後の i32.const 99 は到達不能コードとして構築されない（41 + 1 = 42）。
    {
      id: "E22",
      fixture: "E22",
      title: "strict block break exits with the branch value (42)",
      bytes: e2e_module([0x7F], [0x7F], [0], [
        0x02, 0x7F, // block (result i32)
         0x20, 0, 0x41, 1, 0x6A, // x + 1
         0x0C, 0, // br 0
         0x41, 0x63, // i32.const 99 (到達不能)
         0x0B, // end
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000029"],
      expected_status: "ok",
      expected_value: "i32:0x0000002a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E19: Phase 3 loop（運搬引数 + continue + 状態 local）。
    // f(n, acc0) = v := n; acc := acc0; loop (param v) { acc += v; v /= 2;
    //   br_if 0 (v != 0) }。n=5 の v 列 5,2,1 の合計 8 を返す。
    {
      id: "E23",
      fixture: "E23",
      title: "strict loop with a carried param sums halved values (8)",
      bytes: e2e_module_ex(
        [([0x7F, 0x7F], [0x7F]), ([0x7F], [0x7F])],
        0,
        [2, 1, 0x7F, 1, 0x7F],
        [
          0x20, 1, 0x21, 3, // acc (local3) = acc0
           0x20, 0, // loop 入口引数 = n
           0x03, 0x01, // loop (type1: param i32, result i32)
           0x21, 2, // v (local2) = loop param
           0x20, 3, 0x20, 2, 0x6A, 0x21, 3, // acc += v
           0x20, 2, 0x41, 2, 0x6E, 0x22, 2, // v = v / 2 (div_u) ; tee
           0x20, 2, // cond = v
           0x0D, 0, // br_if 0（continue）
           0x0B, // end loop
           0x1A, // drop（loop の結果 0）
           0x20, 3, // acc
        ],
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000005", "i32:0x00000000"],
      expected_status: "ok",
      expected_value: "i32:0x00000008",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E20: Phase 3 br_table。f(sel, x) = block { block { br_table sel [L1] L0(x) } ;
    //   x + 100 ; br 0 }。sel=5 は default → L0 → 7 + 100 = 107。
    {
      id: "E24",
      fixture: "E24",
      title: "strict br_table dispatches to the default label (x + 100 = 107)",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [
        0x02, 0x7F, // block (result i32) L1
         0x02, 0x7F, // block (result i32) L0
         0x20, 1, // x（分岐引数）
         0x20, 0, // sel（index）
         0x0E, 0x01, 0x01, 0x00, // br_table [1] default 0
         0x0B, // end L0
         0x41, 0xE4, 0x00, 0x6A, // x + 100（i32.const は signed LEB）
         0x0C, 0, // br 0（L1 脱出）
         0x0B, // end L1
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000005", "i32:0x00000007"],
      expected_status: "ok",
      expected_value: "i32:0x0000006b",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E17: Phase 2a select の cond=0（偽値選択）。
    {
      id: "E17",
      fixture: "E17",
      title: "strict select chooses the second operand for zero cond (9)",
      bytes: e2e_module([0x7F, 0x7F, 0x7F], [0x7F], [0], [
        0x20, 0, 0x20, 1, 0x20, 2, 0x1B,
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000007", "i32:0x00000009", "i32:0x00000000"],
      expected_status: "ok",
      expected_value: "i32:0x00000009",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E18: select は両辺を事前評価する（非選択側の div 0 でも trap する）。
    {
      id: "E18",
      fixture: "E18",
      title: "strict select evaluates both operands (trap in the unused side)",
      bytes: e2e_module([0x7F], [0x7F], [0], [
        0x41, 1, 0x41, 0, 0x6D, 0x41, 5, 0x20, 0, 0x1B,
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000000"],
      expected_status: "trap",
      expected_value: "trap:divide_by_zero",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E19: drop は効果を消さない（div 0 の trap が残る）。
    {
      id: "E19",
      fixture: "E19",
      title: "strict drop keeps the trapping division",
      bytes: e2e_module([0x7F], [0x7F], [0], [
        0x20, 0, 0x41, 0, 0x6D, 0x1A, 0x41, 7,
      ]),
      mode: Strict,
      arg_specs: ["i32:0x0000000a"],
      expected_status: "trap",
      expected_value: "trap:divide_by_zero",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E20: i64 select（非 0 cond）。
    {
      id: "E20",
      fixture: "E20",
      title: "strict i64 select (first operand for non-zero cond)",
      bytes: e2e_module([0x7E, 0x7E, 0x7F], [0x7E], [0], [
        0x20, 0, 0x20, 1, 0x20, 2, 0x1B,
      ]),
      mode: Strict,
      arg_specs: [
        "i64:0xfffffffffffffff9", "i64:0x0000000000000009", "i32:0x00000001",
      ],
      expected_status: "ok",
      expected_value: "i64:0xfffffffffffffff9",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E21: Phase 3 入れ子。f(c, x) = block { if c { x + 1 } else { block { x * 3 } } }。
    // c=0 は else 枝 → 5 * 3 = 15。
    {
      id: "E25",
      fixture: "E25",
      title: "strict nested if in block (else: 5 * 3 = 15)",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [
        0x02, 0x7F, // block (result i32)
         0x20, 0, // c
         0x04, 0x7F, // if (result i32)
         0x20, 1, 0x41, 1, 0x6A, // x + 1
         0x05, // else
         0x02, 0x7F, // block (result i32)
         0x20, 1, 0x41, 3, 0x6C, // x * 3
         0x0B, // end block
         0x0B, // end if
         0x0B, // end block
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000000", "i32:0x00000005"],
      expected_status: "ok",
      expected_value: "i32:0x0000000f",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E22: Phase 3 多値ブロック。`TypeIdx` ブロック型 ()->(i32,i32) で 20, 22 を
    // 出し、ブロック脱出後に i32.add で 42 にする（関数結果は 1 値）。
    {
      id: "E26",
      fixture: "E26",
      title: "strict multi-value block (20, 22 -> 42)",
      bytes: e2e_module_ex(
        [([0x7F, 0x7F], [0x7F]), ([], [0x7F, 0x7F])],
        0,
        [0],
        [
          0x02, 0x01, // block (type1: () -> (i32, i32))
           0x41, 0x14, // i32.const 20
           0x41, 0x16, // i32.const 22
           0x0B, // end block
           0x6A, // i32.add
        ],
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000014", "i32:0x00000016"],
      expected_status: "ok",
      expected_value: "i32:0x0000002a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E23: Phase 3 早期 return + 到達不能。f(c, x) = block {
    //   if c { return x + 1; i32.const 99; drop } }; x * 2。c=1 → 5 + 1 = 6。
    {
      id: "E27",
      fixture: "E27",
      title: "strict early return inside if (5 + 1 = 6)",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [
        0x02, 0x40, // block
         0x20, 0, // c
         0x04, 0x40, // if
         0x20, 1, 0x41, 1, 0x6A, // x + 1
         0x0F, // return
         0x41, 0x63, 0x1A, // i32.const 99; drop（到達不能）
         0x0B, // end if
         0x0B, // end block
         0x20, 1, 0x41, 2, 0x6C, // x * 2
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000001", "i32:0x00000005"],
      expected_status: "ok",
      expected_value: "i32:0x00000006",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E24: Phase 3 到達不能の伝播。f(c, x) = if c { unreachable } else { x }。
    // c=1 で then 枝の unreachable に到達し trap する。
    {
      id: "E28",
      fixture: "E28",
      title: "strict unreachable inside if traps",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [
        0x20, 0, // c
         0x04, 0x7F, // if (result i32)
         0x00, // unreachable
         0x05, // else
         0x20, 1, // x
         0x0B, // end
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000001", "i32:0x00000005"],
      expected_status: "trap",
      expected_value: "trap:unreachable",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E25: Phase 3 状態 join（E17-E24 に続く追加ケース）。可変 local 1 を
    // if の両枝で更新し、if の後で読む。c=0 で else 枝 → 7 * 3 = 21。
    // 可変 local の状態が領域 params/results をまたいで join されることを
    // native 実行で確認する（plan §7 の最重要リスク）。
    {
      id: "E29",
      fixture: "E29",
      title: "strict mutable-local state joins across if (7 * 3 = 21)",
      bytes: e2e_module([0x7F, 0x7F, 0x7F], [0x7F], [1, 1, 0x7F], [
        0x20, 0, // c
         0x04, 0x40, // if
         0x20, 1, 0x41, 2, 0x6C, 0x21, 3, // local3 = a * 2
         0x05, // else
         0x20, 2, 0x41, 3, 0x6C, 0x21, 3, // local3 = b * 3
         0x0B, // end if
         0x20, 3, // local.get 3（join 後の状態）
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000000", "i32:0x00000005", "i32:0x00000007"],
      expected_status: "ok",
      expected_value: "i32:0x00000015",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E26: 追加ケース。関数ラベルへの br_if（条件付き return）。
    // f(c, x) = if c { return x }; x + 1。c=1 → 5。
    {
      id: "E30",
      fixture: "E30",
      title: "strict br_if to the function label returns conditionally (5)",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [
        0x20, 1, // x（分岐引数 = 関数結果）
         0x20, 0, // c（cond）
         0x0D, 0x00, // br_if 0（関数ラベル = 条件付き return）
         0x41, 1, 0x6A, // 非分岐: x + 1
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000001", "i32:0x00000005"],
      expected_status: "ok",
      expected_value: "i32:0x00000005",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E27: 追加ケース。関数ラベルを含む br_table（block ラベルと混在）。
    // f(sel, x) = block (result i32) { br_table sel [fn] default=L0 } ; x + 1。
    // sel=0 → 関数ラベル（return x = 5）、それ以外は block 脱出で x + 1。
    {
      id: "E31",
      fixture: "E31",
      title: "strict br_table mixes a function label with a block label (5)",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [
        0x02, 0x7F, // block (result i32) L0
         0x20, 1, // x（分岐引数）
         0x20, 0, // sel（index）
         0x0E, 0x01, 0x01, 0x00, // br_table [1 = 関数ラベル] default 0 = L0
         0x0B, // end L0
         0x41, 1, 0x6A, // x + 1
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00000000", "i32:0x00000005"],
      expected_status: "ok",
      expected_value: "i32:0x00000005",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // -----------------------------------------------------------------
    // Phase 4（E32-E40）: i32/i64 の全算術。
    // 期待値は Wasm 仕様から計算した固定値。実行時に engine オラクルと
    // 別セルで突き合わせる（oracle-expectation / differential）。
    // -----------------------------------------------------------------
    // E32: i64.const identity（全ビット 1 = -1）。f() = i64.const -1。
    {
      id: "E32",
      fixture: "E32",
      title: "strict i64.const -1 identity (all bits set)",
      bytes: e2e_module([], [0x7E], [0], [0x42, 0x7F]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xffffffffffffffff",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E33: i64 add/mul の幅境界。f(a, b) = (a + b) * a。
    // a = i64.max、b = 1 → a + b = i64.min、min * max = 0x8000000000000000。
    {
      id: "E33",
      fixture: "E33",
      title: "strict i64 add/mul wraparound (0x8000000000000000)",
      bytes: e2e_module([0x7E, 0x7E], [0x7E], [0], [
        0x20, 0, 0x20, 1, 0x7C, // a + b
         0x20, 0, 0x7E, // * a
      ]),
      mode: Strict,
      arg_specs: ["i64:0x7fffffffffffffff", "i64:0x0000000000000001"],
      expected_status: "ok",
      expected_value: "i64:0x8000000000000000",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E34: i32 div/rem の境界。f(a, b) = a / 1 + a % b。
    // a = i32.min、b = -1 → div_s(min, 1) = min、rem_s(min, -1) = 0（trap しない）。
    // div_s(min, -1) は trap（integer overflow）であり、runner の trap 分類が
    // Node engine と一致しない（oracle.mbt の注記）ため e2e では比較しない。
    {
      id: "E34",
      fixture: "E34",
      title: "strict i32 div/rem MIN boundaries (rem MIN/-1 = 0)",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [
        0x20, 0, 0x41, 1, 0x6D, // a / 1（i32.div_s）
         0x20, 0, 0x20, 1, 0x6F, // a % b（i32.rem_s）
         0x6A, // add
      ]),
      mode: Strict,
      arg_specs: ["i32:0x80000000", "i32:0xffffffff"],
      expected_status: "ok",
      expected_value: "i32:0x80000000",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E35: i64 div/rem の幅境界（符号あり・符号なし）。
    // f(a, b) = a/b signed + a%b signed + a/b unsigned + a%b unsigned。
    // a = -1、b = 2 → 0 + (-1) + 0x7FFFFFFFFFFFFFFF + 1 = 0x7FFFFFFFFFFFFFFF。
    {
      id: "E35",
      fixture: "E35",
      title: "strict i64 signed/unsigned div/rem boundaries",
      bytes: e2e_module([0x7E, 0x7E], [0x7E], [0], [
        0x20, 0, 0x20, 1, 0x7F, // i64.div_s
         0x20, 0, 0x20, 1, 0x81, 0x7C, // i64.rem_s + add
         0x20, 0, 0x20, 1, 0x80, 0x7C, // i64.div_u + add
         0x20, 0, 0x20, 1, 0x82, 0x7C, // i64.rem_u + add
      ]),
      mode: Strict,
      arg_specs: ["i64:0xffffffffffffffff", "i64:0x0000000000000002"],
      expected_status: "ok",
      expected_value: "i64:0x7fffffffffffffff",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E36: シフト量の mod 幅。f(x, n) = i32.shl(x, n) + i64.shl(i64(x), n + n)。
    // n = 32: i32.shl は 32 & 31 = 0（identity）、i64.shl は n + n = 64 で
    // 64 & 63 = 0（identity）。x = 0x12345678 → 2 * x = 0x2468ACF0。
    {
      id: "E36",
      fixture: "E36",
      title: "strict shift counts mask to the operand width (32/64)",
      bytes: e2e_module([0x7F, 0x7F], [0x7E], [0], [
        0x20, 0, 0x20, 1, 0x74, 0xAD, // i32.shl(x, n) ; i64.extend_i32_u
         0x20, 0, 0xAD, // i64.extend_i32_u(x)
         0x20, 1, 0x20, 1, 0x6A, 0xAD, // i64.extend_i32_u(n + n)
         0x86, // i64.shl
         0x7C, // i64.add
      ]),
      mode: Strict,
      arg_specs: ["i32:0x12345678", "i32:0x00000020"],
      expected_status: "ok",
      expected_value: "i64:0x000000002468acf0",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E37: clz/ctz/popcnt。f(a) = clz(a) + ctz(a) + popcnt(a)。
    // a = 0x00010001 → clz = 15、ctz = 0、popcnt = 2 → 17。
    {
      id: "E37",
      fixture: "E37",
      title: "strict i32 clz/ctz/popcnt (15 + 0 + 2 = 17)",
      bytes: e2e_module([0x7F], [0x7F], [0], [
        0x20, 0, 0x67, // clz
         0x20, 0, 0x68, 0x6A, // ctz + add
         0x20, 0, 0x69, 0x6A, // popcnt + add
      ]),
      mode: Strict,
      arg_specs: ["i32:0x00010001"],
      expected_status: "ok",
      expected_value: "i32:0x00000011",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E38: extend/wrap の連鎖。f(a) = i64.extend_i32_s(a)
    //   + i64.extend_i32_u(a) + extend_i32_u(i32.extend8_s(a))
    //   + extend_i32_u(i32.extend16_s(a)) + i64.extend8_s(i64(a))
    //   + i64.extend16_s(i64(a)) + i64.extend32_s(i64(a))
    //   + extend_i32_u(i32.wrap_i64(i64.extend_i32_s(a)))。
    // a = 0xFFFFFF80（-128）→ 0x00000003FFFFFC00（Node engine で確認済み）。
    {
      id: "E38",
      fixture: "E38",
      title: "strict i32/i64 extend and wrap chains (0x3fffffc00)",
      bytes: e2e_module([0x7F], [0x7E], [0], [
        0x20, 0, 0xAC, // i64.extend_i32_s
         0x20, 0, 0xAD, 0x7C, // extend_i32_u + add
         0x20, 0, 0xC0, 0xAD, 0x7C, // i32.extend8_s ; extend_u ; add
         0x20, 0, 0xC1, 0xAD, 0x7C, // i32.extend16_s ; extend_u ; add
         0x20, 0, 0xAD, 0xC2, 0x7C, // extend_u ; i64.extend8_s ; add
         0x20, 0, 0xAD, 0xC3, 0x7C, // extend_u ; i64.extend16_s ; add
         0x20, 0, 0xAD, 0xC4, 0x7C, // extend_u ; i64.extend32_s ; add
         0x20, 0, 0xAC, 0xA7, 0xAD, 0x7C, // extend_s ; wrap_i64 ; extend_u ; add
      ]),
      mode: Strict,
      arg_specs: ["i32:0xffffff80"],
      expected_status: "ok",
      expected_value: "i64:0x00000003fffffc00",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E39: 符号比較。f(a, b) = lt_s*1 + lt_u*2 + gt_s*4 + gt_u*8 + le_s*16 + ge_s*32。
    // a = -1、b = 0 → lt_s = 1、lt_u = 0、gt_s = 0、gt_u = 1、le_s = 1、ge_s = 0
    // → 1 + 8 + 16 = 25 = 0x19。符号あり/なしで結果が分岐することを確認する。
    {
      id: "E39",
      fixture: "E39",
      title: "strict signed vs unsigned i32 comparisons (25)",
      bytes: e2e_module([0x7F, 0x7F], [0x7F], [0], [
        0x20, 0, 0x20, 1, 0x48, 0x41, 1, 0x6C, // lt_s * 1
         0x20, 0, 0x20, 1, 0x49, 0x41, 2, 0x6C, 0x6A, // lt_u * 2 + add
         0x20, 0, 0x20, 1, 0x4A, 0x41, 4, 0x6C, 0x6A, // gt_s * 4 + add
         0x20, 0, 0x20, 1, 0x4B, 0x41, 8, 0x6C, 0x6A, // gt_u * 8 + add
         0x20, 0, 0x20, 1, 0x4C, 0x41, 16, 0x6C, 0x6A, // le_s * 16 + add
         0x20, 0, 0x20, 1, 0x4E, 0x41, 32, 0x6C, 0x6A, // ge_s * 32 + add
      ]),
      mode: Strict,
      arg_specs: ["i32:0xffffffff", "i32:0x00000000"],
      expected_status: "ok",
      expected_value: "i32:0x00000019",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E40: rotl/rotr。f(a, n) = i64.rotl(a, n) + i64.rotr(a, n)。
    // a = 0x0123456789ABCDEF、n = 8 →
    // rotl = 0x23456789ABCDEF01、rotr = 0xEF0123456789ABCD、
    // 和 = 0x12468ACF13579ACE（Node engine で確認済み）。
    {
      id: "E40",
      fixture: "E40",
      title: "strict i64 rotl/rotr by 8 (0x12468acf13579ace)",
      bytes: e2e_module([0x7E, 0x7E], [0x7E], [0], [
        0x20, 0, 0x20, 1, 0x89, // i64.rotl
         0x20, 0, 0x20, 1, 0x8A, 0x7C, // i64.rotr + add
      ]),
      mode: Strict,
      arg_specs: ["i64:0x0123456789abcdef", "i64:0x0000000000000008"],
      expected_status: "ok",
      expected_value: "i64:0x12468acf13579ace",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E41: SIMD S1 の最小縦断。i32x4 lane で
    // A = [0x11111111, 0x22222222, 0x33333333, 0x44444444]、
    // B = [0x01010101, 0x01010101, 0x01010101, 0x01010101] を
    // v128.xor → lane 3 = 0x45454545。LE 順を逆に実装すると lane 3 が
    // 0x10101010 になるため、16B の LE 解釈と lane 選択の両方を固定できる。
    {
      id: "E41",
      fixture: "E41",
      title: "strict SIMD v128.const/v128.xor/i32x4.extract_lane 3 (0x45454545)",
      bytes: e2e_module([], [0x7F], [0], [
        // v128.const A（16B, LE）
        0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33,
        0x33, 0x44, 0x44, 0x44, 0x44,
        // v128.const B（16B, LE）
         0xFD, 0x0C, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
        // v128.xor
         0xFD, 0x51,
        // i32x4.extract_lane 3
         0xFD, 0x1B, 0x03,
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x45454545",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E42: S2 の v128 受け渡し。f(v128) -> v128 が
    // local.set → local.get → v128.const B → v128.xor → v128 を返し、
    // runner（呼び出し元）が @simd.i32x4_const(A) を渡して返り値の lane 3 を
    // 取り出す（A xor B の lane 3 = 0x45454545）。
    // - SSA の `call` は Phase 7 のため、呼び出し元は e2e runner 側に置く。
    // - Node engine は v128 を JS 境界で渡せないため、オラクルは同じ演算を
    //   行う i32 戻り関数 g を実行する（e2e_oracle_export("E42") = "g"）。
    {
      id: "E42",
      fixture: "E42",
      title: "strict v128 arg/local.set/local.get/xor/return (lane 3 = 0x45454545)",
      bytes: e2e_module_funcs(
        [([0x7B], [0x7B]), ([], [0x7F])],
        [0, 1],
        [("f", 0), ("g", 1)],
        [
          // f(v128) -> v128: 引数（local 0）を get/set/get して B と xor。
          (
            [0],
            [
              0x20, 0x00, // local.get 0
               0x21, 0x00, // local.set 0
               0x20, 0x00, // local.get 0
               0xFD, 0x0C, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
              0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, // v128.const B
               0xFD, 0x51, // v128.xor
            ],
          ),
          // g() -> i32: A xor B の lane 3（Node engine オラクル用）。
          (
            [0],
            [
              0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33,
              0x33, 0x33, 0x44, 0x44, 0x44, 0x44, // v128.const A
               0xFD, 0x0C, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
              0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, // v128.const B
               0xFD, 0x51, // v128.xor
               0xFD, 0x1B, 0x03, // i32x4.extract_lane 3
            ],
          ),
        ],
      ),
      mode: Strict,
      arg_specs: ["v128:0x44444444333333332222222211111111"],
      expected_status: "ok",
      expected_value: "i32:0x45454545",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E43: S2 の整数 lane 23 命令。V = i32x4 [0x80000000, 0xFFFFFFFF,
    // 0x00000001, 0x7FFFFFFF] を i8x16/i16x8/i64x2 としても解釈し、
    // 各命令の結果を i64 チェックサム（acc += v * 131）に畳み込む。
    // 期待値は wasm 仕様からの手計算（E43 body のコメント）と
    // Node engine オラクルの両方で固定する。
    {
      id: "E43",
      fixture: "E43",
      title: "strict integer lane ops checksum (23 mnemonics, i64)",
      bytes: e2e_module([], [0x7E], [0], e2e_e43_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x090076e96735a075",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E44: スカラー float の正常系。f32(a,b) と f64(c,d) の二項 14・単項 14・
    // 比較 12・定数 2 を 1 関数で i64 チェックサムに畳む。定数の NaN payload
    // （f32 0x7FC00001 / f64 0x7FF8000000000001）と -0.0、min/max/copysign の
    // ±0 規則をビットで固定する。期待値は Node engine の実行結果
    // （非 NaN のためビット一致を要求）。
    {
      id: "E44",
      fixture: "E44",
      title: "strict f32/f64 arithmetic, unary, comparisons and bit rules",
      bytes: e2e_module([0x7D, 0x7D, 0x7C, 0x7C], [0x7E], [0], e2e_e44_body()),
      mode: Strict,
      arg_specs: [
        "f32:0x3fc00000", "f32:0xbe800000", "f64:0x3ff8000000000000", "f64:0xbfd0000000000000",
      ],
      expected_status: "ok",
      expected_value: "i64:0x11064b55cf6928b5",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E44: NaN 比較。f32/f64 とも NaN との eq/lt/gt/le/ge は false、ne は true
    // （重み付きマスク = f32.ne(2) + f64.ne(2) = 4）。
    {
      id: "E44-nan-cmp",
      fixture: "E44",
      title: "strict NaN comparisons are false except ne (mask 4)",
      bytes: e2e_module(
        [0x7D, 0x7D, 0x7C, 0x7C],
        [0x7F],
        [0],
        e2e_e44_nan_cmp_body(),
      ),
      mode: Strict,
      arg_specs: [
        "f32:0x7fc00000", "f32:0x3f800000", "f64:0x7ff8000000000000", "f64:0x3ff0000000000000",
      ],
      expected_status: "ok",
      expected_value: "i32:0x00000004",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E44: NaN 値の種別比較（f32.min(NaN, 1.0) → nan:f32。payload は非決定）。
    {
      id: "E44-nan-f32",
      fixture: "E44",
      title: "strict f32 NaN result compares by nan:f32 kind",
      bytes: e2e_module([], [0x7D], [0], [
        0x43, 0x01, 0x00, 0xC0, 0x7F, // f32.const 0x7FC00001 (NaN)
         0x43, 0x00, 0x00, 0x80, 0x3F, // f32.const 1.0
         0x96, // f32.min
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "nan:f32",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E44: NaN 値の種別比較（f64.min(NaN, 1.0) → nan:f64）。
    {
      id: "E44-nan-f64",
      fixture: "E44",
      title: "strict f64 NaN result compares by nan:f64 kind",
      bytes: e2e_module([], [0x7C], [0], [
        0x44, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF8, 0x7F, // f64.const NaN
         0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF0, 0x3F, // f64.const 1.0
         0xA4, // f64.min
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "nan:f64",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: 変換 22 命令。整数→float（convert s/u × i32/i64 × f32/f64）、
    // float→整数（trunc s/u × 4 幅、範囲内入力 3.75）、demote/promote、
    // reinterpret 4 種を i64 チェックサムへ畳む。
    {
      id: "E45",
      fixture: "E45",
      title: "strict float conversions and reinterpret checksum",
      bytes: e2e_module(
        [0x7F, 0x7E, 0x7D, 0x7C],
        [0x7E],
        [0],
        e2e_e45_conv_body(),
      ),
      mode: Strict,
      arg_specs: [
        "i32:0xfffffff9", "i64:0xfffffffffffffff9", "f32:0x40700000", "f64:0x400e000000000000",
      ],
      expected_status: "ok",
      expected_value: "i64:0x87d44fc8c2d8969e",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: trunc の NaN trap（i32.trunc_f32_s(NaN)）。rt ヘルパの
    // "wasm trap: i32.trunc_f64_s" を Node engine と同じ trap:integer_overflow に
    // 正規化して比較する。
    {
      id: "E45-nan-trap",
      fixture: "E45",
      title: "strict i32.trunc_f32_s(NaN) traps (integer_overflow)",
      bytes: e2e_module([], [0x7F], [0], [
        0x43, 0x00, 0x00, 0xC0, 0x7F, // f32.const NaN
         0xA8, // i32.trunc_f32_s
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: trunc の範囲外 trap（i64.trunc_f64_s(1e20)、2^63 以上）。
    {
      id: "E45-range-trap",
      fixture: "E45",
      title: "strict i64.trunc_f64_s(1e20) traps (integer_overflow)",
      bytes: e2e_module([], [0x7E], [0], [
        0x44, 0x40, 0x8C, 0xB5, 0x78, 0x1D, 0xAF, 0x15, 0x44, // f64.const 1e20
         0xB0, // i64.trunc_f64_s
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: trunc の成功境界。i32.trunc_f32_s(-2147483648.0) = i32.min と
    // i32.trunc_f32_u(0.0) = 0 を i64 に畳む（下限が「成功」側であることの固定）。
    {
      id: "E45-trunc-bounds",
      fixture: "E45",
      title: "strict trunc lower bounds succeed (-2^31 and 0)",
      bytes: e2e_module([0x7D, 0x7D], [0x7E], [0], [
        0x20, 0, 0xA8, 0xAC, // i32.trunc_f32_s(-2^31) → i32.min; extend_s
         0x20, 1, 0xA9, 0xAD, // i32.trunc_f32_u(0.0) → 0; extend_u
         0x7C, // i64.add
      ]),
      mode: Strict,
      arg_specs: ["f32:0xcf000000", "f32:0x00000000"],
      expected_status: "ok",
      expected_value: "i64:0xffffffff80000000",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: i32.trunc_f32_s の下限外（-2147483904.0 = 0xCF000001、-2^31 の次の f32）。
    {
      id: "E45-trap-i32s-low",
      fixture: "E45",
      title: "strict i32.trunc_f32_s(-2147483904.0) traps (integer_overflow)",
      bytes: e2e_module([], [0x7F], [0], [
        0x43, 0x01, 0x00, 0x00, 0xCF, // f32.const 0xCF000001
         0xA8, // i32.trunc_f32_s
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: i32.trunc_f32_u の負値（-1.0 < 0）。
    {
      id: "E45-trap-i32u-neg",
      fixture: "E45",
      title: "strict i32.trunc_f32_u(-1.0) traps (integer_overflow)",
      bytes: e2e_module([], [0x7F], [0], [
        0x43, 0x00, 0x00, 0x80, 0xBF, // f32.const -1.0
         0xA9, // i32.trunc_f32_u
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: i32.trunc_f32_u の上限（2^32 は u32 の範囲外）。
    {
      id: "E45-trap-i32u-high",
      fixture: "E45",
      title: "strict i32.trunc_f32_u(2^32) traps (integer_overflow)",
      bytes: e2e_module([], [0x7F], [0], [
        0x43, 0x00, 0x00, 0x80, 0x4F, // f32.const 2^32
         0xA9, // i32.trunc_f32_u
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: i32.trunc_f64_s の NaN。
    {
      id: "E45-trap-i32s-f64-nan",
      fixture: "E45",
      title: "strict i32.trunc_f64_s(NaN) traps (integer_overflow)",
      bytes: e2e_module([], [0x7F], [0], [
        0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF8, 0x7F, // f64.const NaN
         0xAA, // i32.trunc_f64_s
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: i32.trunc_f64_s の上限（2^31 は i32 の範囲外）。
    {
      id: "E45-trap-i32s-f64-high",
      fixture: "E45",
      title: "strict i32.trunc_f64_s(2^31) traps (integer_overflow)",
      bytes: e2e_module([], [0x7F], [0], [
        0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xE0, 0x41, // f64.const 2^31
         0xAA, // i32.trunc_f64_s
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: i64.trunc_f32_s の NaN。
    {
      id: "E45-trap-i64s-f32-nan",
      fixture: "E45",
      title: "strict i64.trunc_f32_s(NaN) traps (integer_overflow)",
      bytes: e2e_module([], [0x7E], [0], [
        0x43, 0x00, 0x00, 0xC0, 0x7F, // f32.const NaN
         0xAE, // i64.trunc_f32_s
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: i64.trunc_f32_s の上限（2^63 は i64 の範囲外）。
    {
      id: "E45-trap-i64s-f32-high",
      fixture: "E45",
      title: "strict i64.trunc_f32_s(2^63) traps (integer_overflow)",
      bytes: e2e_module([], [0x7E], [0], [
        0x43, 0x00, 0x00, 0x00, 0x5F, // f32.const 2^63
         0xAE, // i64.trunc_f32_s
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: i64.trunc_f64_u の負値（-1.0 < 0）。
    {
      id: "E45-trap-i64u-f64-neg",
      fixture: "E45",
      title: "strict i64.trunc_f64_u(-1.0) traps (integer_overflow)",
      bytes: e2e_module([], [0x7E], [0], [
        0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF0, 0xBF, // f64.const -1.0
         0xB1, // i64.trunc_f64_u
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E45: i64.trunc_f64_u の上限（2^64 は u64 の範囲外）。
    {
      id: "E45-trap-i64u-f64-high",
      fixture: "E45",
      title: "strict i64.trunc_f64_u(2^64) traps (integer_overflow)",
      bytes: e2e_module([], [0x7E], [0], [
        0x44, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF0, 0x43, // f64.const 2^64
         0xB1, // i64.trunc_f64_u
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:integer_overflow",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E46: Phase 7-memory-1 の load 14 命令。offset/非アライン/little-endian/
    // sub-width の s/u/float ビットを 1 個の i64 チェックサムで比較する。
    {
      id: "E46",
      fixture: "E46",
      title: "strict basic load 14 (width/sign/LE/offset/unaligned/float bits)",
      bytes: e2e_module_mem([], [0x7E], [0], e2e_e46_load_body(), 1, None, [
        (0, e2e_e46_data()),
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xf54a0c59e1bf25a4",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E46: Phase 7-memory-1 の store 9 命令。sub-width truncate、幅外バイトの
    // 非上書き（0x5A センチネル）、offset/非アライン store、読み戻しの LE。
    {
      id: "E46-store",
      fixture: "E46",
      title: "strict basic store 9 (truncate/LE/offset/unaligned/no overwrite)",
      bytes: e2e_module_mem([], [0x7E], [0], e2e_e46_store_body(), 1, None, [
        (0, e2e_e46_data()),
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x4e50bf1ad8758743",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 1 page の最終有効位置（65532..65535）の i32.load は成功する。
    {
      id: "E47-last-valid",
      fixture: "E47",
      title: "i32.load at the last valid offset (65532) succeeds",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_load_body(0x28, 65532, 2, 0),
        1,
        None,
        [(65532, [0x44, 0x33, 0x22, 0x11])],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x11223344",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 1B 超過（65533）の i32.load は OOB trap。
    {
      id: "E47-oob-one-byte",
      fixture: "E47",
      title: "i32.load one byte past the end traps (out_of_bounds)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_load_body(0x28, 65533, 2, 0),
        1,
        None,
        [(65532, [0x44, 0x33, 0x22, 0x11])],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 8 バイト幅の最終有効位置（65528..65535）は成功する。
    {
      id: "E47-last-valid-i64",
      fixture: "E47",
      title: "i64.load at 65528 (last valid 8-byte window) succeeds",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e47_load_body(0x29, 65528, 3, 0),
        1,
        None,
        [(65528, [0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11])],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x1122334455667788",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 8 バイト幅で 1B 超過（65529+8 > 65536）は OOB trap。
    {
      id: "E47-oob-width8",
      fixture: "E47",
      title: "i64.load crossing the end traps (65529 + 8 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e47_load_body(0x29, 65529, 3, 0),
        1,
        None,
        [(65528, [0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11])],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 2 バイト幅で 1B 超過（65535+2 > 65536）は OOB trap。
    {
      id: "E47-oob-width2",
      fixture: "E47",
      title: "i32.load16_u crossing the end traps (65535 + 2 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_load_body(0x2F, 65535, 1, 0),
        1,
        None,
        [(65534, [0xAA, 0xBB])],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 巨大 offset（65536）。ea = 0 + 65536 で OOB trap。
    {
      id: "E47-oob-offset",
      fixture: "E47",
      title: "i32.load with offset=65536 traps (out_of_bounds)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_load_body(0x28, 0, 2, 65536),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: offset=0x80000000（u32 の上位ビット）。`mem_addr` の u64 計算で
    // 0x7FFFFFF0 を超えるため、境界検査より前の実効アドレス計算で trap する。
    {
      id: "E47-oob-huge-offset",
      fixture: "E47",
      title: "i32.load with offset=0x80000000 traps at effective address",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        [
          0x41, 0x00, // i32.const 0
           0x28, 0x02, 0x80, 0x80, 0x80, 0x80, 0x08, // i32.load offset=0x80000000
        ],
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 0 ページメモリへのアクセスは OOB trap（Node/Legacy と同じ語彙）。
    {
      id: "E47-oob-zero-page",
      fixture: "E47",
      title: "load on a zero-page memory traps (out_of_bounds)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_load_body(0x28, 0, 2, 0),
        0,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 部分 store 失敗時のメモリ不変。成功した store8(65534, 0x11) は残り、
    // OOB の i32.store(65533) は 1 バイトも書かない（Node の trap 後メモリで検査）。
    {
      id: "E47-partial-store-unchanged",
      fixture: "E47",
      title: "failed partial store does not write memory",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_partial_store_body(),
        1,
        None,
        [(65532, [0xAA, 0xBB, 0xCC, 0xDD])],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 同一アドレスへの複数 store の順序（store 1 → store 2 → load = 2）。
    {
      id: "E47-store-order",
      fixture: "E47",
      title: "two stores to the same address keep program order (2)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_store_order_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000002",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: load と store の順序（store7 → load7 → store9 → load9 のチェックサム）。
    {
      id: "E47-load-store-order",
      fixture: "E47",
      title: "load/store interleaving keeps program order (checksum)",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e47_load_store_order_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x0000000000f42430",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 評価順 addr → val。addr の 1/0 が val の OOB load より先に trap。
    {
      id: "E47-order-addr-before-val",
      fixture: "E47",
      title: "store evaluates address before value (divide_by_zero first)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_order_addr_before_val_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:divide_by_zero",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: store の境界検査はオペランド評価の後。val の 1/0 が先に trap。
    {
      id: "E47-order-value-before-bounds",
      fixture: "E47",
      title: "store operand trap precedes the bounds check (divide_by_zero)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_order_value_trap_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:divide_by_zero",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 未使用 load の trap 保持（drop しても削除されない）。
    {
      id: "E47-oob-load-unused",
      fixture: "E47",
      title: "unused OOB load still traps (not DCE'd)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_oob_load_unused_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: 未使用 store の trap 保持（結果を持たない store も削除されない）。
    {
      id: "E47-oob-store-unused",
      fixture: "E47",
      title: "OOB store without a following load still traps",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e47_oob_store_unused_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: if の両枝の store（cond=1 は 11、cond=0 は 22）と join 後の load。
    {
      id: "E47-mem-in-if",
      fixture: "E47",
      title: "store in the taken if branch is visible after the join (11)",
      bytes: e2e_module_mem(
        [0x7F],
        [0x7F],
        [0],
        e2e_e47_mem_in_if_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000001"],
      expected_status: "ok",
      expected_value: "i32:0x0000000b",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    {
      id: "E47-mem-in-if-else",
      fixture: "E47",
      title: "store in the else branch is visible after the join (22)",
      bytes: e2e_module_mem(
        [0x7F],
        [0x7F],
        [0],
        e2e_e47_mem_in_if_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000000"],
      expected_status: "ok",
      expected_value: "i32:0x00000016",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E47: loop 本体の store を 3 反復（i=0,1,2）し、脱出後の load は 2。
    {
      id: "E47-mem-in-loop",
      fixture: "E47",
      title: "store in a loop body runs in source order per iteration (2)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [1, 1, 0x7F],
        e2e_e47_mem_in_loop_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000002",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: SIMD S3a の v128.load。16B の LE 解釈・lane 選択・非アライン
    // （offset=7 / addr=3）・align=2（自然整列未満）を i64 チェックサムで比較する。
    {
      id: "E48-load",
      fixture: "E48",
      title: "strict v128.load 16B (LE/lanes/offset/unaligned)",
      bytes: e2e_module_mem([], [0x7E], [0], e2e_e48_load_body(), 1, None, [
        (0, e2e_e48_data()),
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x000e7bd6f19773f2",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: SIMD S3a の v128.store → v128.load の roundtrip。非アライン store、
    // 16B の外（センチネル）を壊さないことを i64 チェックサムで比較する。
    {
      id: "E48-store",
      fixture: "E48",
      title: "strict v128.store roundtrip (16B, unaligned, no overwrite)",
      bytes: e2e_module_mem([], [0x7E], [0], e2e_e48_store_body(), 1, None, [
        (0, e2e_e48_data()),
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x00124f17f1ed4eaa",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: v128.store の offset（addr=0 offset=16 → 実効 16..31）。同じ offset の
    // v128.load で読み戻し、実効アドレスの外（15/32）が変わらないことも確認する。
    {
      id: "E48-store-offset",
      fixture: "E48",
      title: "strict v128.store with offset=16 roundtrip (unaligned align=2)",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e48_store_offset_body(),
        1,
        None,
        [(0, e2e_e48_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x00246173f72d4a43",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: 16B 幅の最終有効位置（65520 = byte_len - 16）は成功する。
    {
      id: "E48-last-valid",
      fixture: "E48",
      title: "v128.load at the last valid 16-byte offset (65520) succeeds",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e48_last_valid_body(),
        1,
        None,
        [(65520, e2e_e48_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x8f8e8d8c",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: 1B 超過（65521 + 16 > 65536）の v128.load は OOB trap。
    {
      id: "E48-oob-one-byte",
      fixture: "E48",
      title: "v128.load one byte past the end traps (out_of_bounds)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e48_oob_load_body(65521),
        1,
        None,
        [(65520, e2e_e48_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: 1B 超過（65521）の v128.store は OOB trap（16B 幅の検査）。
    {
      id: "E48-oob-store",
      fixture: "E48",
      title: "v128.store crossing the end traps (65521 + 16 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e48_oob_store_body(65521),
        1,
        None,
        [(65520, e2e_e48_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: offset=0x80000000（u32 上位ビット）は実効アドレス計算で OOB trap。
    {
      id: "E48-oob-offset-huge",
      fixture: "E48",
      title: "v128.load with offset=0x80000000 traps at the effective address",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e48_oob_huge_offset_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: 未使用 v128.load の trap 保持（drop しても削除されない）。
    {
      id: "E48-oob-load-unused",
      fixture: "E48",
      title: "unused OOB v128.load still traps (not DCE'd)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e48_oob_load_unused_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: 未使用 v128.store の trap 保持（結果を持たない store も削除されない）。
    {
      id: "E48-oob-store-unused",
      fixture: "E48",
      title: "OOB v128.store without a following load still traps",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e48_oob_store_unused_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: 評価順 addr → val。addr の 1/0 が val の OOB v128.load より先に trap。
    {
      id: "E48-order-addr-before-val",
      fixture: "E48",
      title: "v128.store evaluates the address before the value (divide_by_zero first)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e48_order_addr_before_val_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:divide_by_zero",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: v128.load → v128.store → v128.load の順序（store を跨いだ load の値）。
    {
      id: "E48-load-store-order",
      fixture: "E48",
      title: "v128.load/store/load keeps program order (checksum)",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e48_load_store_order_body(),
        1,
        None,
        [(0, e2e_e48_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x0002273b610d8a48",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E48: 16B OOB store は 1 バイトも書かない（Node の trap 後メモリで検査）。
    {
      id: "E48-partial-store-unchanged",
      fixture: "E48",
      title: "failed 16-byte v128.store does not write memory",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e48_oob_store_body(65521),
        1,
        None,
        [(65520, e2e_e48_partial_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: SIMD S3b の拡張 load 6 命令。8B 読みの符号拡張・ゼロ拡張を
    // i16x8 / i32x4 / i64x2 の全 lane で区別し、非アラインと offset も見る。
    {
      id: "E49-extend",
      fixture: "E49",
      title: "strict v128.load8x8/16x4/32x2 s/u (8B, unaligned, offset)",
      bytes: e2e_module_mem([], [0x7E], [0], e2e_e49_extend_body(), 1, None, [
        (0, e2e_e49_data()),
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x001fceb03c65322a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: splat 4 命令。読み込んだスカラーが全 lane に複製されることを
    // 全 lane 抽出で確認する（1/2/4/8B の全幅）。
    {
      id: "E49-splat",
      fixture: "E49",
      title: "strict v128.load8/16/32/64_splat replicates into all lanes",
      bytes: e2e_module_mem([], [0x7E], [0], e2e_e49_splat_body(), 1, None, [
        (0, e2e_e49_data()),
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x003f576b75f6587e",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: zero 2 命令。下位 lane に値、上位 lane がゼロであることを全 lane で
    // 確認する（offset・非アライン含む）。
    {
      id: "E49-zero",
      fixture: "E49",
      title: "strict v128.load32_zero/64_zero zero the upper lanes",
      bytes: e2e_module_mem([], [0x7E], [0], e2e_e49_zero_body(), 1, None, [
        (0, e2e_e49_data()),
      ]),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x002ce5170c46cfae",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: lane load 4 命令。指定 lane だけが読み込み値に変わり、他の lane は
    // 入力ベクタ V のままであることを全 lane 抽出で確認する。
    {
      id: "E49-lane-load",
      fixture: "E49",
      title: "strict v128.load8/16/32/64_lane updates only the target lane",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e49_lane_load_body(),
        1,
        None,
        [(0, e2e_e49_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x2f081066830e4ccf",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: lane store 4 命令。指定 lane の幅だけが書き換わり、前後のバイトと
    // 他の lane・入力ベクタ V が不変であることを v128.load で読み戻して確認する。
    {
      id: "E49-lane-store",
      fixture: "E49",
      title: "strict v128.store8/16/32/64_lane writes only the lane bytes",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e49_lane_store_body(),
        1,
        None,
        [(0, e2e_e49_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x0045f0b2fdedc283",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 1B 幅の最終有効位置 65535（byte_len - 1）は成功する。
    {
      id: "E49-last-valid-1",
      fixture: "E49",
      title: "v128.load8_splat at the last valid 1-byte offset (65535) succeeds",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e49_last_valid_1_body(),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x000000008b3ca360",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 1B 幅の 1B 超過（65536）は OOB trap。
    {
      id: "E49-oob-1",
      fixture: "E49",
      title: "v128.load8_splat one byte past the end traps (out_of_bounds)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_load_splat_body(0x07, 65536, 0),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 2B 幅の最終有効位置 65534（byte_len - 2）は成功する。
    {
      id: "E49-last-valid-2",
      fixture: "E49",
      title: "v128.load16_splat at the last valid 2-byte offset (65534) succeeds",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e49_last_valid_2_body(),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x00000045b71d5ce0",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 2B 幅の 1B 超過（65535 + 2 > 65536）は OOB trap。
    {
      id: "E49-oob-2",
      fixture: "E49",
      title: "v128.load16_splat crossing the end traps (65535 + 2 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_load_splat_body(0x08, 65535, 1),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 4B 幅（load32_zero / load32_splat）の最終有効位置 65532 は成功する。
    {
      id: "E49-last-valid-4",
      fixture: "E49",
      title: "v128.load32_zero/splat at the last valid 4-byte offset (65532) succeed",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e49_last_valid_4_body(),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x002b928c1f1bd708",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 4B 幅の 1B 超過（65533 + 4 > 65536）の load32_zero は OOB trap。
    {
      id: "E49-oob-4-zero",
      fixture: "E49",
      title: "v128.load32_zero crossing the end traps (65533 + 4 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_load_splat_body(0x5C, 65533, 2),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 4B 幅の 1B 超過（65533）の load32_splat は OOB trap。
    {
      id: "E49-oob-4-splat",
      fixture: "E49",
      title: "v128.load32_splat crossing the end traps (65533 + 4 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_load_splat_body(0x09, 65533, 2),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 8B 幅の最終有効位置 65528 は、拡張 load 6 + load64_splat +
    // load64_zero のすべてが成功する。
    {
      id: "E49-last-valid-8",
      fixture: "E49",
      title: "v128 8-byte loads at the last valid offset (65528) succeed",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e49_last_valid_8_body(),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x795f824b75652240",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 8B 幅の 1B 超過（65529 + 8 > 65536）の拡張 load は OOB trap。
    {
      id: "E49-oob-8-extend",
      fixture: "E49",
      title: "v128.load8x8_s crossing the end traps (65529 + 8 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_load_splat_body(0x01, 65529, 3),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 8B 幅の 1B 超過（65529）の load64_splat は OOB trap。
    {
      id: "E49-oob-8-splat",
      fixture: "E49",
      title: "v128.load64_splat crossing the end traps (65529 + 8 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_load_splat_body(0x0A, 65529, 3),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 8B 幅の 1B 超過（65529）の load64_zero は OOB trap。
    {
      id: "E49-oob-8-zero",
      fixture: "E49",
      title: "v128.load64_zero crossing the end traps (65529 + 8 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_load_splat_body(0x5D, 65529, 3),
        1,
        None,
        [(65528, e2e_e49_end8_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: lane 命令の最終有効位置。各幅の lane load と lane store が
    // byte_len - width で成功する。
    {
      id: "E49-last-valid-lane",
      fixture: "E49",
      title: "v128 lane load/store at the last valid offset per width succeed",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e49_last_valid_lane_body(),
        1,
        None,
        [(65520, e2e_e49_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x96dba1564e74a480",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 8B lane load の 1B 超過（65536）は OOB trap。
    {
      id: "E49-oob-lane-load-8",
      fixture: "E49",
      title: "v128.load8_lane one byte past the end traps",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_lane_load_body(0x54, 65536, 0),
        1,
        None,
        [(65520, e2e_e49_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 16B lane load の 1B 超過（65535 + 2 > 65536）は OOB trap。
    {
      id: "E49-oob-lane-load-16",
      fixture: "E49",
      title: "v128.load16_lane crossing the end traps (65535 + 2 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_lane_load_body(0x55, 65535, 1),
        1,
        None,
        [(65520, e2e_e49_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 32 lane load の 1B 超過（65533 + 4 > 65536）は OOB trap。
    {
      id: "E49-oob-lane-load-32",
      fixture: "E49",
      title: "v128.load32_lane crossing the end traps (65533 + 4 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_lane_load_body(0x56, 65533, 2),
        1,
        None,
        [(65520, e2e_e49_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 64 lane load の 1B 超過（65529 + 8 > 65536）は OOB trap。
    {
      id: "E49-oob-lane-load-64",
      fixture: "E49",
      title: "v128.load64_lane crossing the end traps (65529 + 8 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_lane_load_body(0x57, 65529, 3),
        1,
        None,
        [(65520, e2e_e49_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 8B lane store の 1B 超過（65536）は OOB trap。
    {
      id: "E49-oob-lane-store-8",
      fixture: "E49",
      title: "v128.store8_lane one byte past the end traps",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_lane_store_body(0x58, 65536, 0, 15),
        1,
        None,
        [(65520, e2e_e49_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 16B lane store の 1B 超過（65535 + 2 > 65536）は OOB trap。
    {
      id: "E49-oob-lane-store-16",
      fixture: "E49",
      title: "v128.store16_lane crossing the end traps (65535 + 2 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_lane_store_body(0x59, 65535, 1, 7),
        1,
        None,
        [(65520, e2e_e49_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 32 lane store の 1B 超過（65533 + 4 > 65536）は OOB trap。
    {
      id: "E49-oob-lane-store-32",
      fixture: "E49",
      title: "v128.store32_lane crossing the end traps (65533 + 4 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_lane_store_body(0x5A, 65533, 2, 3),
        1,
        None,
        [(65520, e2e_e49_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 64 lane store の 1B 超過（65529 + 8 > 65536）は OOB trap。
    {
      id: "E49-oob-lane-store-64",
      fixture: "E49",
      title: "v128.store64_lane crossing the end traps (65529 + 8 > 65536)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_lane_store_body(0x5B, 65529, 3, 1),
        1,
        None,
        [(65520, e2e_e49_last_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 未使用 lane store の trap 保持（offset=0x80000000 の実効アドレス OOB）。
    {
      id: "E49-oob-lane-store-unused",
      fixture: "E49",
      title: "unused v128.store8_lane still traps at the effective address",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_lane_store_unused_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: 未使用の OOB 拡張 load の trap 保持（drop しても削除されない）。
    {
      id: "E49-oob-extend-unused",
      fixture: "E49",
      title: "unused OOB v128.load8x8_s still traps (not DCE'd)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_extend_unused_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: offset=0x80000000（u32 上位ビット）の load16x4_u は実効アドレス OOB。
    {
      id: "E49-oob-offset-huge",
      fixture: "E49",
      title: "v128.load16x4_u with offset=0x80000000 traps at the effective address",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_offset_huge_body(),
        1,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: lane store の評価順 addr → vec。addr の 1/0 が vec の OOB load より
    // 先に trap する。
    {
      id: "E49-order-addr-before-vec",
      fixture: "E49",
      title: "v128.store8_lane evaluates the address before the vector (divide_by_zero first)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_order_addr_before_vec_body(),
        1,
        None,
        [(0, e2e_e49_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:divide_by_zero",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: lane load の評価順 addr → vec。addr の 1/0 が vec の OOB load より
    // 先に trap する。
    {
      id: "E49-order-lane-load-addr-before-vec",
      fixture: "E49",
      title: "v128.load8_lane evaluates the address before the vector (divide_by_zero first)",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_order_lane_load_body(),
        1,
        None,
        [(0, e2e_e49_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:divide_by_zero",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: lane store → load の順序。store8/32/64_lane が直後の load に見え、
    // 幅外のバイトが変わらないことを確認する。
    {
      id: "E49-lane-store-order",
      fixture: "E49",
      title: "v128.store lane updates are visible to following loads in program order",
      bytes: e2e_module_mem(
        [],
        [0x7E],
        [0],
        e2e_e49_lane_store_order_body(),
        1,
        None,
        [(0, e2e_e49_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x001339dc108eae28",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E49: OOB な 64 lane store は 1 バイトも書かない（Node の trap 後メモリと
    // 生成コードの check_bytes 経由の静的検査で確認）。
    {
      id: "E49-partial-lane-store-unchanged",
      fixture: "E49",
      title: "failed v128.store64_lane does not write memory",
      bytes: e2e_module_mem(
        [],
        [0x7F],
        [0],
        e2e_e49_oob_store64_lane_body(),
        1,
        None,
        [(65520, e2e_e48_partial_data())],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E51-logic: S4a の v128.not/and/andnot/or。A, B は全バイトで異なり、
    // 各結果の i32x4 lane を lane 重み付き（順序依存）i64 チェックサムで固定。
    {
      id: "E51-logic",
      fixture: "E51",
      title: "strict v128.not/and/andnot/or known bit patterns (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e51_logic_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xffa1c7d3017d4da7",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E51-bitselect: (a&c)|(b&~c) を 8 ビット境界パターン（0x00/0xFF/0x01/
    // 0x80/0x7F/0xFE を含むマスク C）で検証する。
    {
      id: "E51-bitselect",
      fixture: "E51",
      title: "strict v128.bitselect (a&mask)|(b&~mask) with 8-bit boundary patterns",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e51_bitselect_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x061106516bef132b",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E51-shuffle: 2 入力 A/B から lane 即値 0/15/16/31（A[0], A[15], B[0],
    // B[15]）を選び、全 16 出力 lane を extract_lane で確認。境界即値 0/31 の
    // 交互列も確認する。
    {
      id: "E51-shuffle",
      fixture: "E51",
      title: "strict i8x16.shuffle selects lanes 0/15/16/31 from two inputs",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e51_shuffle_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xecbeeb1a849bef12",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E51-swizzle: index 0..15（恒等）と範囲外 index 混在列。`@simd.i8x16_swizzle`
    // の実測規約（index >= 16 は 0 を返す）を固定する。
    {
      id: "E51-swizzle",
      fixture: "E51",
      title: "strict i8x16.swizzle indices 0..15 and out-of-range (>=16 yields 0)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e51_swizzle_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x21bf289ef7cc0cd5",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E50: S4 前確認。v128 を block/if/loop で運搬する。
    // block (result v128) の br 0 → if (param v128)(result v128) の then 通過
    // → loop (param v128)(result v128) の x1 後方分岐 → i32x4.extract_lane 3。
    // f(1) = A ^ B' ^ B' = A の lane 3 = 0x44444444（Node engine でも確認）。
    {
      id: "E50",
      fixture: "E50",
      title: "strict v128 block/if/loop carrying (br 0 / br_if, lane 3 = 0x44444444)",
      bytes: e2e_module_ex(
        [([0x7F], [0x7F]), ([0x7B], [0x7B])],
        0,
        [1, 1, 0x7B],
        [
          // block (result v128) { v128.const A; br 0 }
          0x02, 0x7B, 0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22,
          0x33, 0x33, 0x33, 0x33, 0x44, 0x44, 0x44, 0x44, 0x0C, 0x00, 0x0B,
          // local.get 0; if (param v128)(result v128)  then: 素通し
           0x20, 0x00, 0x04, 0x01, 0x05, 0xFD, 0x0C, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
          0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFD,
          0x51, 0x0B,
          // loop (param v128)(result v128): xor B'; local.set 1;
          // local.get 1 ×2; i32x4.bitmask; br_if 0
           0x03, 0x01, 0xFD, 0x0C, 0x00, 0x00, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00,
          0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFD, 0x51, 0x21, 0x01,
          0x20, 0x01, 0x20, 0x01, 0xFD, 0xA4, 0x01, 0x0D, 0x00, 0x0B,
          // i32x4.extract_lane 3
           0xFD, 0x1B, 0x03,
        ],
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000001"],
      expected_status: "ok",
      expected_value: "i32:0x44444444",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E52-unary: abs（-128 → 0x80 の wrap を含む）/ neg（-128 → -128）/
    // popcnt（0x00=0, 0xFF=8, 0x0F=4, 0x01=1 など）。全 16 lane を順序依存の
    // i64 チェックサムで engine オラクルと比較する。
    {
      id: "E52-unary",
      fixture: "E52",
      title: "strict i8x16.abs/neg/popcnt boundary bytes (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e52_unary_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xb601ed8156d1c43f",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E52-addsub: add/sub の wrap と add_sat_s/u・sub_sat_s/u の飽和境界
    // （127+1, 100+100, -128+-1, 255+1, 200+100, -128-1, 127-(-1), 0-1, 5-10）。
    {
      id: "E52-addsub",
      fixture: "E52",
      title: "strict i8x16 add/sub wrap and saturating add/sub boundaries (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e52_addsub_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x6beb105b57218583",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E52-minmax-avgr: min_s/min_u/max_s/max_u の signed/unsigned 境界と、
    // avgr_u の (a+b+1)>>1（255+255=255, 1+2=2, 0+0=0 を含む）。
    {
      id: "E52-minmax-avgr",
      fixture: "E52",
      title: "strict i8x16 min_s/min_u/max_s/max_u boundaries and avgr_u (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e52_minmax_avgr_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x9f100a374bfc19e1",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E52-shift-shl: i8x16.shl に count 0/1/7/8/9/15/255（count & 7 =
    // 0/1/7/0/1/7/7）を適用し、桁落ちとマスクを engine オラクルと比較する。
    {
      id: "E52-shift-shl",
      fixture: "E52",
      title: "strict i8x16.shl counts 0/1/7/8/9/15/255 (mask count & 7)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e52_shift_body(0x6B)),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xee763427c8411f56",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E52-shift-shr-s: 算術右シフトの符号拡張と count & 7 マスク。
    {
      id: "E52-shift-shr-s",
      fixture: "E52",
      title: "strict i8x16.shr_s counts 0/1/7/8/9/15/255 (sign extension, count & 7)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e52_shift_body(0x6C)),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xc05b9fe8fcaf2a26",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E52-shift-shr-u: 論理右シフトのゼロ拡張と count & 7 マスク。
    {
      id: "E52-shift-shr-u",
      fixture: "E52",
      title: "strict i8x16.shr_u counts 0/1/7/8/9/15/255 (zero extension, count & 7)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e52_shift_body(0x6D)),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x287d16ea539d7622",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E53-i8x16: i8x16 の 10 比較すべて。0x00/0x01、0x7F/0x80、0xFF/0x00 の
    // s/u 差と等値 4 組を 16 lane に割り当て、結果マスク（0xFF/0x00）の全 lane を
    // 通し重み付き i64 チェックサムで engine オラクルと比較する。
    {
      id: "E53-i8x16",
      fixture: "E53",
      title: "strict i8x16 eq/ne/lt/gt/le/ge s/u masks at 8-bit boundaries (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e53_i8x16_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x5fb9a092475458a0",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E53-i16x8: i16x8 の 10 比較すべて。0x7FFF/0x8000、0xFFFF/0x0000 の
    // s/u 差と等値（0x8000/0x7FFF）を 8 lane に割り当て、マスク
    // （0xFFFF/0x0000）の全 lane を比較する。
    {
      id: "E53-i16x8",
      fixture: "E53",
      title: "strict i16x8 eq/ne/lt/gt/le/ge s/u masks at 16-bit boundaries (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e53_i16x8_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xc2cc1b7e40c6e450",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E53-i32x4: i32x4 の 10 比較すべて。0x7FFFFFFF/0x80000000、
    // 0xFFFFFFFF/0x00000000 の s/u 差と 0x80000000 の等値を 4 lane に割り当て、
    // マスク（0xFFFFFFFF/0）の全 lane を比較する。
    {
      id: "E53-i32x4",
      fixture: "E53",
      title: "strict i32x4 eq/ne/lt/gt/le/ge s/u masks at 32-bit boundaries (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e53_i32x4_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xe72177213906fcb8",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E53-i64x2: 符号付き 6 比較（eq/ne/lt_s/gt_s/le_s/ge_s）。0x7FFFFFFF.../
    // 0x80000000... と -1/0、および等値（0x80000000.../0）の 2 組を全 6 演算に
    // 適用し、i64x2.extract_lane で全 1/0 のマスクを確認する。
    {
      id: "E53-i64x2",
      fixture: "E53",
      title: "strict i64x2 eq/ne/lt/gt/le/ge_s signed masks at 64-bit boundaries (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e53_i64x2_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xd72630df3332c3b8",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E54-unary: i16x8.abs / neg。abs(-32768) と neg(-32768) が 0x8000 の
    // まま（wrap）返る境界を含む全 8 lane を順序依存 i64 チェックサムで
    // engine オラクルと比較する。
    {
      id: "E54-unary",
      fixture: "E54",
      title: "strict i16x8.abs/neg boundary lanes (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e54_unary_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x8e6b7db4fb541b04",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E54-addsub: add/sub の i16 wrap と add_sat_s/u・sub_sat_s/u の飽和境界
    // （32767+1、-32768+(-1)、32767+32767、65535+1、-32768+(-32768)、
    // 0+65535、-32768-1、16384+16384）。
    {
      id: "E54-addsub",
      fixture: "E54",
      title: "strict i16x8 add/sub wrap and saturating add/sub boundaries (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e54_addsub_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x04e20e3ea2a0a52b",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E54-minmax-avgr: min_s/min_u/max_s/max_u の signed/unsigned 境界と、
    // avgr_u の (a+b+1)>>1（65535+65535=65535、1+2=2、0+0=0 を含む）。
    {
      id: "E54-minmax-avgr",
      fixture: "E54",
      title: "strict i16x8 min_s/min_u/max_s/max_u boundaries and avgr_u (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e54_minmax_avgr_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x019dbea405fed1cc",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E54-mul: 0x8000*2 / 0x7FFF*0x7FFF / 0xFFFF*0xFFFF / 0x8000*0x8000 /
    // 0x4000*4 / 0xFFFF*2 / 0x7FFF*2 / 0x8000*0xFFFF の i16 下位 16bit wrap。
    {
      id: "E54-mul",
      fixture: "E54",
      title: "strict i16x8.mul low-16 wrap boundaries (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e54_mul_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x6f0cfb26a6a658dc",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E54-q15mulr: sat_s((a*b+0x4000)>>15)。(-32768)*(-32768) は +32768 から
    // 32767 へ飽和、0x4000 の丸め、0x7FFF*0x7FFF=0x7FFE、負側 -32767 を含む。
    {
      id: "E54-q15mulr",
      fixture: "E54",
      title: "strict i16x8.q15mulr_sat_s rounding and +32767 saturation (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e54_q15_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x5da71a8cad592df2",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E54-shift-shl: i16x8.shl に count 0/1/8/15/16/17/255（count & 15 =
    // 0/1/8/15/0/1/15）を適用し、桁落ちとマスクを engine オラクルと比較する。
    {
      id: "E54-shift-shl",
      fixture: "E54",
      title: "strict i16x8.shl counts 0/1/8/15/16/17/255 (mask count & 15)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e54_shift_body(0x8B)),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x87098cdc3e9a57fa",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E54-shift-shr-s: 算術右シフトの符号拡張と count & 15 マスク。
    {
      id: "E54-shift-shr-s",
      fixture: "E54",
      title: "strict i16x8.shr_s counts 0/1/8/15/16/17/255 (sign extension, count & 15)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e54_shift_body(0x8C)),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x3a3c6f0857083c42",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E54-shift-shr-u: 論理右シフトのゼロ拡張と count & 15 マスク。
    {
      id: "E54-shift-shr-u",
      fixture: "E54",
      title: "strict i16x8.shr_u counts 0/1/8/15/16/17/255 (zero extension, count & 15)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e54_shift_body(0x8D)),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x5e64af41f6bef1b2",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i32x4-unary: i32x4.abs / neg。abs/neg(0x80000000) が 0x80000000 の
    // まま（wrap）返る境界を含む 2 入力 × 2 演算 × 4 lane を順序依存 i64
    // チェックサムで engine オラクルと比較する。
    {
      id: "E55-i32x4-unary",
      fixture: "E55",
      title: "strict i32x4.abs/neg boundary lanes (INT_MIN wrap, i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e55_i32x4_unary_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xeda127cbd5ad1894",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i32x4-addsub: add/sub の 32-bit wrap（0x7FFFFFFF+1、INT_MIN+INT_MIN、
    // 0xFFFFFFFF+0xFFFFFFFF、0-(-1) 等）を 2 入力対 × 2 演算で比較する。
    {
      id: "E55-i32x4-addsub",
      fixture: "E55",
      title: "strict i32x4 add/sub 32-bit wrap boundaries (i64 checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i32x4_bin_body(
          [
            (e2e_e55_i32x4_addsub_a1(), e2e_e55_i32x4_addsub_b1()),
            (e2e_e55_i32x4_addsub_a2(), e2e_e55_i32x4_addsub_b2()),
          ],
          [0xAE, 0xB1],
        ),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x3a3a06ef3340ac34",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i32x4-mul: 0x80000000*2=0、0xFFFFFFFF*0xFFFFFFFF=1、
    // 0x7FFFFFFF*0x7FFFFFFF=1、0x10000*0x10000=0、任意パターン
    // 0x12345678*0x9ABCDEF0=0x242D2080 の下位 32bit wrap。
    {
      id: "E55-i32x4-mul",
      fixture: "E55",
      title: "strict i32x4.mul low-32 wrap boundaries (i64 checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i32x4_bin_body(
          [
            (e2e_e55_i32x4_mul_a1(), e2e_e55_i32x4_mul_b1()),
            (e2e_e55_i32x4_mul_a2(), e2e_e55_i32x4_mul_b2()),
          ],
          [0xB5],
        ),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xfedc49a72b6b4836",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i32x4-minmax: min_s/min_u/max_s/max_u の s/u 境界
    // （0x7FFFFFFF/0x80000000、0xFFFFFFFF/0、等値）を 2 入力対で比較する。
    {
      id: "E55-i32x4-minmax",
      fixture: "E55",
      title: "strict i32x4 min_s/min_u/max_s/max_u boundaries (i64 checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i32x4_bin_body(
          [
            (e2e_e55_i32x4_minmax_a1(), e2e_e55_i32x4_minmax_b1()),
            (e2e_e55_i32x4_minmax_a2(), e2e_e55_i32x4_minmax_b2()),
          ],
          [0xB6, 0xB7, 0xB8, 0xB9],
        ),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x74b67ed8bb6e1a5e",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i32x4-shift-shl: i32x4.shl に count 0/1/16/31/32/33/255
    // （count & 31 = 0/1/16/31/0/1/31）を適用し、桁落ちとマスクを比較する。
    {
      id: "E55-i32x4-shift-shl",
      fixture: "E55",
      title: "strict i32x4.shl counts 0/1/16/31/32/33/255 (mask count & 31)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i32x4_shift_body(0xAB),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xbdd252256608600a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i32x4-shift-shr-s: 算術右シフトの符号拡張と count & 31 マスク。
    {
      id: "E55-i32x4-shift-shr-s",
      fixture: "E55",
      title: "strict i32x4.shr_s counts 0/1/16/31/32/33/255 (sign extension, count & 31)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i32x4_shift_body(0xAC),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xd226d501795c0152",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i32x4-shift-shr-u: 論理右シフトのゼロ拡張と count & 31 マスク。
    {
      id: "E55-i32x4-shift-shr-u",
      fixture: "E55",
      title: "strict i32x4.shr_u counts 0/1/16/31/32/33/255 (zero extension, count & 31)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i32x4_shift_body(0xAD),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xe2019b6948c1c28a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i64x2-unary: i64x2.abs / neg。abs/neg(0x8000000000000000) が
    // 0x8000000000000000 のまま（wrap）返る境界を含む。
    {
      id: "E55-i64x2-unary",
      fixture: "E55",
      title: "strict i64x2.abs/neg boundary lanes (INT64_MIN wrap, i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e55_i64x2_unary_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xfece3e1424b6d726",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i64x2-addsub: add/sub の 64-bit wrap（0x7FFF...+1、INT64_MIN+INT64_MIN、
    // (-1)+(-1)、0-(-1) 等）。
    {
      id: "E55-i64x2-addsub",
      fixture: "E55",
      title: "strict i64x2 add/sub 64-bit wrap boundaries (i64 checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i64x2_bin_body(
          [
            (e2e_e55_i64x2_addsub_a1(), e2e_e55_i64x2_addsub_b1()),
            (e2e_e55_i64x2_addsub_a2(), e2e_e55_i64x2_addsub_b2()),
          ],
          [0xCE, 0xD1],
        ),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x01341bfe6d1177ac",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i64x2-mul: 0x8000000000000000*2=0、(-1)*(-1)=1、
    // 0x7FFF...*0x7FFF...=1、任意パターンの下位 64bit wrap。
    {
      id: "E55-i64x2-mul",
      fixture: "E55",
      title: "strict i64x2.mul low-64 wrap boundaries (i64 checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i64x2_bin_body(
          [
            (e2e_e55_i64x2_mul_a1(), e2e_e55_i64x2_mul_b1()),
            (e2e_e55_i64x2_mul_a2(), e2e_e55_i64x2_mul_b2()),
          ],
          [0xD5],
        ),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x6cda3b17e4260fa4",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i64x2-shift-shl: i64x2.shl に count 0/1/32/63/64/65/255
    // （count & 63 = 0/1/32/63/0/1/63）を適用し、桁落ちとマスクを比較する。
    {
      id: "E55-i64x2-shift-shl",
      fixture: "E55",
      title: "strict i64x2.shl counts 0/1/32/63/64/65/255 (mask count & 63)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i64x2_shift_body(0xCB),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x61c5ea23067326dc",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i64x2-shift-shr-s: 算術右シフトの符号拡張と count & 63 マスク。
    {
      id: "E55-i64x2-shift-shr-s",
      fixture: "E55",
      title: "strict i64x2.shr_s counts 0/1/32/63/64/65/255 (sign extension, count & 63)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i64x2_shift_body(0xCC),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xe7115782da8ac6bb",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E55-i64x2-shift-shr-u: 論理右シフトのゼロ拡張と count & 63 マスク。
    {
      id: "E55-i64x2-shift-shr-u",
      fixture: "E55",
      title: "strict i64x2.shr_u counts 0/1/32/63/64/65/255 (zero extension, count & 63)",
      bytes: e2e_module(
        [],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e55_i64x2_shift_body(0xCD),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x5930d644f1af2b77",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-narrow-i8x16: i8x16.narrow_i16x8_s/u の飽和境界（127/128/-128/-129、
    // 255、-1、65535→0（u））と 2 入力の連結順（A が下位 8 lane、B が上位 8 lane）。
    {
      id: "E56-narrow-i8x16",
      fixture: "E56",
      title: "strict i8x16.narrow_i16x8_s/u saturation boundaries and operand order (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_narrow_i8_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x4992e1208b5ce826",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-narrow-i16x8: i16x8.narrow_i32x4_s/u の飽和境界（32767/32768/-32768/
    // -32769、65535/65536、INT_MIN、負値→0（u））を 2 入力対で確認する。
    {
      id: "E56-narrow-i16x8",
      fixture: "E56",
      title: "strict i16x8.narrow_i32x4_s/u saturation boundaries and operand order (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_narrow_i16_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xdd42f8dfa234326d",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-extend-i16x8: i16x8.extend_{low,high}_i8x16_{s,u} の下位/上位半分と
    // 符号拡張/ゼロ拡張（-128/-1 等）。
    {
      id: "E56-extend-i16x8",
      fixture: "E56",
      title: "strict i16x8.extend_{low,high}_i8x16_{s,u} sign/zero extension (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_extend_i16_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x6c6a5b125418ffba",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-extend-i32x4: i32x4.extend_{low,high}_i16x8_{s,u}（-32768/-1 等）。
    {
      id: "E56-extend-i32x4",
      fixture: "E56",
      title: "strict i32x4.extend_{low,high}_i16x8_{s,u} sign/zero extension (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_extend_i32_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xdbf885902b688412",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-extend-i64x2: i64x2.extend_{low,high}_i32x4_{s,u}（0x80000000 が
    // s で -2147483648、u で +2147483648 になる境界を含む）。
    {
      id: "E56-extend-i64x2",
      fixture: "E56",
      title: "strict i64x2.extend_{low,high}_i32x4_{s,u} sign/zero extension (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_extend_i64_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x50b316dffe640f6a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-extmul-i16x8: i16x8.extmul_{low,high}_i8x16_{s,u} の境界
    // （-128*-128=16384、255*255=65025（u）、-128*127=-16256）と low/high。
    {
      id: "E56-extmul-i16x8",
      fixture: "E56",
      title: "strict i16x8.extmul_{low,high}_i8x16_{s,u} boundaries (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_extmul_i16_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x78b9b9e20fbeebd6",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-extmul-i32x4: i32x4.extmul_{low,high}_i16x8_{s,u} の境界
    // （-32768*-32768=0x40000000、65535*65535=0xFFFE0001（u））。
    {
      id: "E56-extmul-i32x4",
      fixture: "E56",
      title: "strict i32x4.extmul_{low,high}_i16x8_{s,u} boundaries (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_extmul_i32_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xb38f7cf1c00ba58c",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-extmul-i64x2: i64x2.extmul_{low,high}_i32x4_{s,u} の境界
    // （(-1)*(-1)=1（s）、0xFFFFFFFF*0xFFFFFFFF=0xFFFFFFFE00000001（u）、
    // (-2^31)*(-2^31)=0x4000000000000000）。
    {
      id: "E56-extmul-i64x2",
      fixture: "E56",
      title: "strict i64x2.extmul_{low,high}_i32x4_{s,u} boundaries (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_extmul_i64_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x7d0ff9daa6465412",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-extadd-i16x8: i16x8.extadd_pairwise_i8x16_s/u の隣接ペア和
    // （255+255=510（u）、-128+-128=-256（s）、-1+-1 等）。
    {
      id: "E56-extadd-i16x8",
      fixture: "E56",
      title: "strict i16x8.extadd_pairwise_i8x16_s/u pairwise sums (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_extadd_i16_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x5efe753886920458",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-extadd-i32x4: i32x4.extadd_pairwise_i16x8_s/u の隣接ペア和
    // （-32768+-32768=-65536（s）、65536（u）、65535+65535=131070（u））。
    {
      id: "E56-extadd-i32x4",
      fixture: "E56",
      title: "strict i32x4.extadd_pairwise_i16x8_s/u pairwise sums (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_extadd_i32_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x91ef7a77efdd2f0c",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E56-dot-i16x8: i32x4.dot_i16x8_s のペア積和（-32768*-32768*2 の wrap で
    // 0x80000000、32767^2*2、負値 -11/-4000000/-25 等）。
    {
      id: "E56-dot-i16x8",
      fixture: "E56",
      title: "strict i32x4.dot_i16x8_s pairwise dot products with 2^31 wrap (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e56_dot_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x09c8942f400e615f",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E57-splat-lane-f32x4: f32x4.splat（5 値）・extract_lane 全 4 lane・
    // replace_lane 全 4 lane（他 lane 不変）。NaN は canonical へ正規化。
    {
      id: "E57-splat-lane-f32x4",
      fixture: "E57",
      title: "strict f32x4 splat, extract_lane all lanes and replace_lane (i64 checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7D],
        e2e_e57_splat_lane_f32_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xd17f4d30ce018759",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E57-splat-lane-f64x2: f64x2.splat（5 値）・extract_lane 全 2 lane・
    // replace_lane lane 0/1（他 lane 不変）。NaN は canonical へ正規化。
    {
      id: "E57-splat-lane-f64x2",
      fixture: "E57",
      title: "strict f64x2 splat, extract_lane all lanes and replace_lane (i64 checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7C],
        e2e_e57_splat_lane_f64_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x7c944e61386fe187",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E57-arith-f32x4: f32x4.abs/neg（±0 の符号・±inf・subnormal・NaN）、
    // sqrt（0, -0, 4, 2, -1, ±inf, subnormal）、add/sub/mul/div（通常値・±0・
    // ±inf・subnormal・NaN・0 除算・overflow/underflow）。
    {
      id: "E57-arith-f32x4",
      fixture: "E57",
      title: "strict f32x4 abs/neg/sqrt/add/sub/mul/div with ±0, ±inf, subnormal and NaN",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7D],
        e2e_e57_arith_f32_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x7df2837dadfd76c1",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E57-arith-f64x2: f64x2.abs/neg/sqrt/add/sub/mul/div（±0・±inf・subnormal・
    // NaN・0 除算・overflow/underflow・-inf 同士を含む）。
    {
      id: "E57-arith-f64x2",
      fixture: "E57",
      title: "strict f64x2 abs/neg/sqrt/add/sub/mul/div with ±0, ±inf, subnormal and NaN",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7C],
        e2e_e57_arith_f64_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x73be96c231ace436",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E57-minmax-f32x4: f32x4.min/max/pmin/pmax。NaN 伝播と pmin/pmax の
    // 引数順依存（pmin(NaN,1) と pmin(1,NaN)）、±0 の規則差、通常値、±inf。
    {
      id: "E57-minmax-f32x4",
      fixture: "E57",
      title: "strict f32x4 min/max/pmin/pmax with NaN order and ±0 rules (i64 checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7D],
        e2e_e57_minmax_f32_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xc3bc7e5631800000",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E57-minmax-f64x2: f64x2.min/max/pmin/pmax。NaN 順序差と ±0 差を含む。
    {
      id: "E57-minmax-f64x2",
      fixture: "E57",
      title: "strict f64x2 min/max/pmin/pmax with NaN order and ±0 rules (i64 checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7C],
        e2e_e57_minmax_f64_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xcb30000000000000",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E57-rounding-f32x4: f32x4.ceil/floor/trunc/nearest。nearest の ties-to-even
    // （0.5/1.5/2.5/-0.5）、負値、±0、整数境界（2^24±1）、±inf、NaN。
    {
      id: "E57-rounding-f32x4",
      fixture: "E57",
      title: "strict f32x4 ceil/floor/trunc/nearest with ties-to-even and boundaries",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7D],
        e2e_e57_rounding_f32_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xf63facc7898de7dc",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E57-rounding-f64x2: f64x2.ceil/floor/trunc/nearest。0.5 ties の even 丸め、
    // 負値、±0、2^52 整数境界、±inf、NaN。
    {
      id: "E57-rounding-f64x2",
      fixture: "E57",
      title: "strict f64x2 ceil/floor/trunc/nearest with ties-to-even and boundaries",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7C],
        e2e_e57_rounding_f64_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x1f00000000000000",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E58-cmp-f32x4: f32x4 の比較 6 命令（eq/ne/lt/gt/le/ge）。NaN は全比較
    // false・ne のみ true、±0 は eq 真、大小と subnormal、マスク全ビット 1/0 を
    // i32x4 lane の 0xFFFFFFFF/0 としてチェックサムで検証する。
    {
      id: "E58-cmp-f32x4",
      fixture: "E58",
      title: "strict f32x4 eq/ne/lt/gt/le/ge masks with NaN, ±0, ordering and full-bit masks (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e58_cmp_f32_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xb7c805728fee827e",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E58-cmp-f64x2: f64x2 の比較 6 命令。NaN 同士・NaN 対有限・±0 の両方向・
    // 大小・inf 対 max・subnormal を 7 入力対で検証し、4 本の i32 lane マスクを
    // 全ビット 1/0 として畳む。
    {
      id: "E58-cmp-f64x2",
      fixture: "E58",
      title: "strict f64x2 eq/ne/lt/gt/le/ge masks with NaN, ±0, ordering and full-bit masks (i64 checksum)",
      bytes: e2e_module([], [0x7E], [1, 1, 0x7B], e2e_e58_cmp_f64_body()),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xb880b827a341c9b0",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E58-demote-f64x2: f64x2 → f32x4 demote。通常値・±0・f64 subnormal・
    // f32 subnormal への丸め・ties-to-even・±inf・overflow・NaN と上位 2 lane = 0。
    {
      id: "E58-demote-f64x2",
      fixture: "E58",
      title: "strict f32x4.demote_f64x2_zero with ties-to-even, subnormals, ±inf, NaN and zero upper lanes",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7D],
        e2e_e58_demote_f64_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x7160f8e8bbb0b58a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E58-promote-f32x4: f32x4 → f64x2 promote_low。下位 2 lane の正確拡張と
    // 上位 2 lane 無視、subnormal（f64 normal 化）・±0・±inf・NaN。
    {
      id: "E58-promote-f32x4",
      fixture: "E58",
      title: "strict f64x2.promote_low_f32x4 with subnormals, ±inf, NaN and ignored upper lanes",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7C],
        e2e_e58_promote_f32_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xa9151cf040000000",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E58-convert-f32x4: i32x4 → f32x4 convert_s/u。INT_MIN/INT_MAX、-1、0、1、
    // 2^24 と 2^31/2^32 境界の ties-to-even、unsigned の 0xFFFFFFFF → 2^32。
    {
      id: "E58-convert-f32x4",
      fixture: "E58",
      title: "strict f32x4.convert_i32x4_s/u with INT_MIN/INT_MAX, ties-to-even and unsigned bounds",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7D],
        e2e_e58_convert_f32_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x41d3393db1443698",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E58-convert-f64x2: i32x4 下位 2 lane → f64x2 convert_low_s/u。上位 2 lane が
    // 無視されることと INT_MIN/INT_MAX/-1/0/1 の正確変換を検証する。
    {
      id: "E58-convert-f64x2",
      fixture: "E58",
      title: "strict f64x2.convert_low_i32x4_s/u converts only the low two i32 lanes",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7B, 1, 0x7C],
        e2e_e58_convert_f64_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xbcc962fede400000",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E58-trunc-sat-f32x4: f32x4 → i32x4 trunc_sat_s/u。NaN → 0、±inf 飽和、
    // 範囲外有限値の飽和、負値の _u → 0、小数切り捨て（trap なし）。
    {
      id: "E58-trunc-sat-f32x4",
      fixture: "E58",
      title: "strict i32x4.trunc_sat_f32x4_s/u with NaN→0, ±inf saturation, negative _u and fractional truncation",
      bytes: e2e_module(
        [0x7F],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e58_trunc_sat_f32_body(),
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000000"],
      expected_status: "ok",
      expected_value: "i64:0xcb955d972f8df805",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E58-trunc-sat-f64x2: f64x2 → i32x4 trunc_sat_s_zero/u_zero。NaN → 0、
    // ±inf/範囲外の飽和、負値の _u → 0、小数切り捨て、上位 2 lane = 0。
    {
      id: "E58-trunc-sat-f64x2",
      fixture: "E58",
      title: "strict i32x4.trunc_sat_f64x2_s/u_zero with saturation, NaN→0 and zeroed upper lanes",
      bytes: e2e_module(
        [0x7F],
        [0x7E],
        [1, 1, 0x7B],
        e2e_e58_trunc_sat_f64_body(),
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000000"],
      expected_status: "ok",
      expected_value: "i64:0x9ea2d1abe696bbc6",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E59-scalar-const-get: i32/i64/f32/f64 global の const 初期化を get し、
    // 順序依存の i64 チェックサムへ畳む（immutable/mutable 混在）。
    {
      id: "E59-scalar-const-get",
      fixture: "E59",
      title: "strict i32/i64/f32/f64 global const init and get (i64 checksum)",
      bytes: e2e_module_globals(
        [],
        [0x7E],
        [0],
        e2e_e59_scalar_const_get_body(),
        e2e_globals([
          e2e_global_i32(0x12345678, false),
          e2e_global_i64(5000000000L, true),
          e2e_global_f32(0x3FC00000, false),
          e2e_global_f64(0xC004000000000000L, true),
        ]),
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x0002be82482df529",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E59-scalar-set-order: mutable global の set→get、set/get/set 順序、
    // 未使用 global.get（g4）を含む。i32/i64/f32/f64 すべてを更新して読む。
    {
      id: "E59-scalar-set-order",
      fixture: "E59",
      title: "strict mutable scalar global set/get order and unused get DCE (i64 checksum)",
      bytes: e2e_module_globals(
        [],
        [0x7E],
        [0],
        e2e_e59_scalar_set_order_body(),
        e2e_globals([
          e2e_global_i32(10, true),
          e2e_global_i64(-3L, true),
          e2e_global_f32(0x3FC00000, true),
          e2e_global_f64(0xC004000000000000L, true),
          e2e_global_i32(99, false),
        ]),
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x0000000000000037",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E59-scalar-bits: f32/f64 global の NaN payload・-0.0 をビット保持で get し、
    // mutable global へ f32/f64 定数（NaN payload・最小 subnormal）を set→get する。
    {
      id: "E59-scalar-bits",
      fixture: "E59",
      title: "strict f32/f64 global init/get/set preserve NaN payload and -0.0 bits",
      bytes: e2e_module_globals(
        [],
        [0x7E],
        [0],
        e2e_e59_scalar_bits_body(),
        e2e_globals([
          e2e_global_f32(0x7FC12345, false),
          e2e_global_f64(0x7FF8000000001234L, true),
          e2e_global_f32(0x80000000, true),
          e2e_global_f64(0x8000000000000000L, false),
        ]),
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xc916a54836875e5d",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E59-v128-get-simd: v128.const で初期化した mutable/immutable global を
    // get し、i32x4.add → i32x4.mul の結果を 4 lane の順序依存チェックサムへ畳む。
    {
      id: "E59-v128-get-simd",
      fixture: "E59",
      title: "strict v128 const global get into i32x4.add/mul with lane checksum",
      bytes: e2e_module_globals(
        [],
        [0x7E],
        [2, 1, 0x7E, 1, 0x7B],
        e2e_e59_v128_get_simd_body(),
        e2e_globals([
          e2e_global_v128([0x01020304, 0x10, 0x7FFFFFFF, 0x80000000], true),
          e2e_global_v128([1, 0xFFFFFFFF, 2, 3], false),
          e2e_global_v128(
            [0x11111111, 0x22222222, 0x33333333, 0x44444444],
            false,
          ),
        ]),
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x001968ef868b964a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E59-v128-set-roundtrip: v128 global の set→get roundtrip を 3 個の
    // global で行い、global export "g" = g0（V128）も生成物に含める。
    {
      id: "E59-v128-set-roundtrip",
      fixture: "E59",
      title: "strict v128 global set→get roundtrip across multiple globals and exported global",
      bytes: e2e_module_globals(
        [],
        [0x7E],
        [2, 1, 0x7E, 1, 0x7B],
        e2e_e59_v128_set_roundtrip_body(),
        e2e_globals([
          e2e_global_v128([0, 0, 0, 0], true),
          e2e_global_v128([5, 6, 7, 8], true),
          e2e_global_v128([0x10000, 0x20000, 0x30000, 0x40000], false),
        ]),
        [("g", 0)],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x00000022d69433b4",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E59-v128-dce-order: 未使用の immutable v128 global get（g1）を drop し、
    // g0 へ 2 回 set（9 → 8）してから get する。生成コードで未使用 get の削除と
    // set の順序を確認する。
    {
      id: "E59-v128-dce-order",
      fixture: "E59",
      title: "strict v128 global unused get DCE and consecutive set order",
      bytes: e2e_module_globals(
        [],
        [0x7E],
        [2, 1, 0x7E, 1, 0x7B],
        e2e_e59_v128_dce_order_body(),
        e2e_globals([
          e2e_global_v128([0, 0, 0, 0], true),
          e2e_global_v128([0xDEADBEEF, 1, 2, 3], false),
        ]),
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x0000000001148940",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E60-quiet-f32x4: S6b sNaN quieting。f32x4.min/max（4 入力対）と
    // ceil/floor/trunc/nearest（5 ベクタ + qNaN payload exact 1 ベクタ）を、
    // 整数 lane 抽出の quiet 検査 fold で検証する。
    {
      id: "E60-quiet-f32x4",
      fixture: "E60",
      title: "strict f32x4 min/max/ceil/floor/trunc/nearest quiet signaling NaN (bit-level checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [4, 1, 0x7E, 1, 0x7B, 1, 0x7F, 1, 0x7F],
        e2e_e60_quiet_f32_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xe64df822cc58c644",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E60-quiet-f64x2: S6b sNaN quieting。f64x2.min/max（5 入力対）と
    // ceil/floor/trunc/nearest（9 ベクタ + qNaN payload exact 2 ベクタ）を、
    // 整数 lane 抽出の quiet 検査 fold で検証する。
    {
      id: "E60-quiet-f64x2",
      fixture: "E60",
      title: "strict f64x2 min/max/ceil/floor/trunc/nearest quiet signaling NaN (bit-level checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [4, 1, 0x7E, 1, 0x7B, 1, 0x7E, 1, 0x7F],
        e2e_e60_quiet_f64_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x088cf83934f85528",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E60-pminpmax-f32x4: pmin/pmax はオペランド選択（ラップ・quiet 化しない）。
    // 第 1 オペランドの sNaN がそのまま選択されるビットを exact fold で固定し、
    // 生成コードに quiet ヘルパが付かないことも静的検査する。
    {
      id: "E60-pminpmax-f32x4",
      fixture: "E60",
      title: "strict f32x4 pmin/pmax preserve sNaN operand bits (no quieting, exact checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7E, 1, 0x7B],
        e2e_e60_pminpmax_f32_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xcea3b1fae18c33b8",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E60-pminpmax-f64x2: pmin/pmax の sNaN 第 1 オペランド選択・qNaN payload・
    // ±0 ties・大小順序を exact fold で固定し、quiet ヘルパ非生成を静的検査する。
    {
      id: "E60-pminpmax-f64x2",
      fixture: "E60",
      title: "strict f64x2 pmin/pmax preserve sNaN operand bits (no quieting, exact checksum)",
      bytes: e2e_module(
        [],
        [0x7E],
        [2, 1, 0x7E, 1, 0x7B],
        e2e_e60_pminpmax_f64_body(),
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xac1ca147f4f5d0ff",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E61-call-scalar-types: i32/i64/f32/f64 の callee を直接呼び、引数と
    // 戻り値の型（4 型）が境界を越えて正しく運ばれること・ネストした加算を
    // チェックサムで検証する。
    {
      id: "E61-call-scalar-types",
      fixture: "E61",
      title: "strict direct calls with i32/i64/f32/f64 params and results (i64 checksum)",
      bytes: e2e_module_calls(
        [
          ([0x7F], [0x7F]),
          ([0x7E], [0x7E]),
          ([0x7D], [0x7D]),
          ([0x7C], [0x7C]),
          ([0x7F, 0x7E, 0x7D, 0x7C], [0x7E]),
        ],
        [0, 1, 2, 3, 4],
        [("f", 4)],
        e2e_e61_scalar_types_bodies(),
        None,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [
        "i32:0x00000005", "i64:0x0000000000000007", "f32:0x40400000", "f64:0x4010000000000000",
      ],
      expected_status: "ok",
      expected_value: "i64:0x41134567ca3bce06",
      expected_ssa_functions: 5,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E61-call-void-order: 0 結果 callee の bump を step がネストして呼び、
    // caller は step(10) → step(1) の順に呼ぶ。global 更新の順序と 0 結果
    // 呼び出しの保持を検証する。
    {
      id: "E61-call-void-order",
      fixture: "E61",
      title: "strict zero-result direct calls update a mutable global in order",
      bytes: e2e_module_calls(
        [([0x7F], []), ([0x7F], []), ([], [0x7F])],
        [0, 1, 2],
        [("f", 2)],
        e2e_e61_void_order_bodies(),
        Some(e2e_globals([e2e_global_i32(0, true)])),
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000021",
      expected_ssa_functions: 3,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E61-call-global-mem: callee が mutable global と memory を更新し、
    // caller が呼び出し結果・load・global を順に i64 へ畳む（副作用と順序）。
    {
      id: "E61-call-global-mem",
      fixture: "E61",
      title: "strict direct calls whose callee writes a global and memory (i64 checksum)",
      bytes: e2e_module_calls(
        [([0x7F, 0x7F], [0x7F]), ([0x7F], [0x7E])],
        [0, 1],
        [("f", 1)],
        e2e_e61_global_mem_bodies(),
        Some(e2e_globals([e2e_global_i32(0, true)])),
        Some(1),
        [],
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000004"],
      expected_status: "ok",
      expected_value: "i64:0x00000a08d2b3e8d1",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E61-call-recursion: 自己再帰 fact と相互再帰 is_even/is_odd（同一
    // シグネチャの slot 0/1/2）を caller が呼ぶ。
    {
      id: "E61-call-recursion",
      fixture: "E61",
      title: "strict recursive and mutually recursive direct calls (i64 checksum)",
      bytes: e2e_module_calls(
        [([0x7F], [0x7F]), ([0x7F, 0x7F], [0x7E])],
        [0, 0, 0, 1],
        [("f", 3)],
        e2e_e61_recursion_bodies(),
        None,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000005", "i32:0x00000007"],
      expected_status: "ok",
      expected_value: "i64:0x0000000007270e01",
      expected_ssa_functions: 4,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E61-call-arg-order: 引数評価中に global を書き換える 2 引数呼び出し。
    // 引数の評価順（左から右）と callee への受け渡し順が値に現れる。
    {
      id: "E61-call-arg-order",
      fixture: "E61",
      title: "strict direct call argument evaluation and passing order",
      bytes: e2e_module_calls(
        [([0x7F, 0x7F], [0x7F]), ([0x7F], [0x7F])],
        [0, 1],
        [("f", 1)],
        e2e_e61_arg_order_bodies(),
        Some(e2e_globals([e2e_global_i32(0, true)])),
        None,
        [],
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000005"],
      expected_status: "ok",
      expected_value: "i32:0x0009431f",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E61-call-unused-result: 副作用のある callee の結果を drop しても
    // 呼び出しが残り、global の更新が起きる。
    {
      id: "E61-call-unused-result",
      fixture: "E61",
      title: "strict direct calls with dropped results keep their side effects",
      bytes: e2e_module_calls(
        [([0x7F], [0x7F]), ([], [0x7F])],
        [0, 1],
        [("f", 1)],
        e2e_e61_unused_result_bodies(),
        Some(e2e_globals([e2e_global_i32(100, true)])),
        None,
        [],
      ),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000070",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E61-call-trap-unreachable: callee boom の unreachable trap が wrap →
    // caller へ伝播する（3 関数は同一シグネチャで slot 0/1/2）。
    {
      id: "E61-call-trap-unreachable",
      fixture: "E61",
      title: "strict callee unreachable traps propagate through nested direct calls",
      bytes: e2e_module_calls(
        [([0x7F], [0x7F])],
        [0, 0, 0],
        [("f", 2)],
        e2e_e61_trap_unreachable_bodies(),
        None,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000001"],
      expected_status: "trap",
      expected_value: "trap:unreachable",
      expected_ssa_functions: 3,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E61-call-trap-oob: callee peek の out of bounds load trap が caller へ
    // 伝播する（memory 1 ページ、addr = 10 + 65530 = 65540）。
    {
      id: "E61-call-trap-oob",
      fixture: "E61",
      title: "strict callee out-of-bounds memory trap propagates to the caller",
      bytes: e2e_module_calls(
        [([0x7F], [0x7F])],
        [0, 0],
        [("f", 1)],
        e2e_e61_trap_oob_bodies(),
        None,
        Some(1),
        [],
      ),
      mode: Strict,
      arg_specs: ["i32:0x0000000a"],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E61-call-v128: v128 引数 2 個・v128 戻り値の vadd と v128→v128 の
    // vxor をネストして呼び、4 lane を i64 チェックサムへ畳む。
    {
      id: "E61-call-v128",
      fixture: "E61",
      title: "strict direct calls passing and returning v128 values (i64 checksum)",
      bytes: e2e_module_calls(
        [([0x7B, 0x7B], [0x7B]), ([0x7B], [0x7B]), ([0x7F, 0x7F], [0x7E])],
        [0, 1, 2],
        [("f", 2)],
        e2e_e61_v128_bodies(),
        None,
        None,
        [],
      ),
      mode: Strict,
      arg_specs: ["i32:0x00000005", "i32:0x00000007"],
      expected_status: "ok",
      expected_value: "i64:0x0000274caf4574f4",
      expected_ssa_functions: 3,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E62-indirect-scalar-types: funcref table 0 に i32/i64/f32/f64 の 1 引数
    // callee 4 個を置き、caller が各型の type index で call_indirect する。
    // 引数・結果の型、table index、canonical sig の取り違えを i64 チェックサムで固定。
    {
      id: "E62-indirect-scalar-types",
      fixture: "E62",
      title: "strict call_indirect dispatches i32/i64/f32/f64 callees from a funcref table",
      bytes: e2e_e62_scalar_types_bytes(),
      mode: Strict,
      arg_specs: [
        "i32:0xffffffd6", "i64:0x0000000000000064", "f32:0x40400000", "f64:0x4008000000000000",
      ],
      expected_status: "ok",
      expected_value: "i64:0x410b4567ca3bcca0",
      expected_ssa_functions: 5,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E62-indirect-v128: table 0（scalar combine）と table 1（v128 sig の 2 関数）を
    // 使い分け、i32→i32x4.splat→v128 引数/戻りの call_indirect 2 回（table 1 の
    // 同一シグネチャ index 0/1）を経由して 4 lane チェックサムを返す。
    {
      id: "E62-indirect-v128",
      fixture: "E62",
      title: "strict call_indirect carries v128 across two funcref tables and folds lanes",
      bytes: e2e_e62_v128_bytes(),
      mode: Strict,
      arg_specs: ["i32:0x00000007", "i32:0x00000005"],
      expected_status: "ok",
      expected_value: "i64:0x0002527bb3985a90",
      expected_ssa_functions: 4,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E62-indirect-arg-order: 2 引数 callee への call_indirect で、引数 1・引数 2 の
    // 評価がそれぞれ global を書き換える。Wasm の評価順（左→右）と stack 順
    // `[arg1, arg2, index]` が値に現れる。
    {
      id: "E62-indirect-arg-order",
      fixture: "E62",
      title: "strict call_indirect evaluates arguments left-to-right with side effects and index last",
      bytes: e2e_e62_arg_order_bytes(),
      mode: Strict,
      arg_specs: ["i32:0x00000003"],
      expected_status: "ok",
      expected_value: "i32:0x00009e39",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E62-indirect-recursion: 自己再帰 fact と相互再帰 even/odd が同じ funcref table
    // の index 0/1/2 を call_indirect で呼び合い、caller も 3 つを間接呼び出しする。
    {
      id: "E62-indirect-recursion",
      fixture: "E62",
      title: "strict call_indirect recursive and mutually recursive calls select table entries",
      bytes: e2e_e62_recursion_bytes(),
      mode: Strict,
      arg_specs: ["i32:0x00000005", "i32:0x00000007"],
      expected_status: "ok",
      expected_value: "i64:0x0000000000124f81",
      expected_ssa_functions: 4,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E62-indirect-callee-global-mem: 間接呼び出しした callee が mutable global と
    // memory を更新し、caller が呼び出し後の global と 2 つの load を畳み込む。
    {
      id: "E62-indirect-callee-global-mem",
      fixture: "E62",
      title: "strict call_indirect callee updates mutable global and memory in order",
      bytes: e2e_e62_callee_global_mem_bytes(),
      mode: Strict,
      arg_specs: ["i32:0x00000010"],
      expected_status: "ok",
      expected_value: "i64:0x0000132375326cdb",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E62-indirect-trap-oob: table 長 2 に対し index 2 は範囲外。Node engine の
    // "table index is out of bounds" と同じ trap:out_of_bounds。
    {
      id: "E62-indirect-trap-oob",
      fixture: "E62",
      title: "strict call_indirect out-of-bounds table index traps",
      bytes: e2e_e62_trap_bytes(),
      mode: Strict,
      arg_specs: ["i32:0x00000002"],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E62-indirect-trap-oob-neg: index -1 も範囲外（明示 bounds check の符号なし比較を
    // 通して trap:out_of_bounds。生配列アクセスの target 依存 panic では通らない）。
    {
      id: "E62-indirect-trap-oob-neg",
      fixture: "E62",
      title: "strict call_indirect negative table index traps as out of bounds",
      bytes: e2e_e62_trap_bytes(),
      mode: Strict,
      arg_specs: ["i32:0xffffffff"],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E62-indirect-trap-uninitialized: table の index 1 は未初期化（elem は index 0 のみ）。
    // Node engine は "function signature mismatch" として分類するため、runner の
    // "wasm trap: uninitialized table element" と同じ trap:indirect_call_type_mismatch。
    {
      id: "E62-indirect-trap-uninitialized",
      fixture: "E62",
      title: "strict call_indirect uninitialized table element traps",
      bytes: e2e_e62_trap_bytes(),
      mode: Strict,
      arg_specs: ["i32:0x00000001"],
      expected_status: "trap",
      expected_value: "trap:indirect_call_type_mismatch",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E62-indirect-trap-mismatch: callee は (i64)->i64 だが call site の type index は
    // (i32)->i32。実行時シグネチャ検査が trap:indirect_call_type_mismatch になる。
    {
      id: "E62-indirect-trap-mismatch",
      fixture: "E62",
      title: "strict call_indirect signature mismatch traps",
      bytes: e2e_e62_mismatch_bytes(),
      mode: Strict,
      arg_specs: ["i32:0x00000007"],
      expected_status: "trap",
      expected_value: "trap:indirect_call_type_mismatch",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E63-callfree-loop-v128: call を含まない v128 メモリループ（k1 相当の簡易版）。
    // v128.load + v128.store をループ内で行い、n=4・src=0・dst=128 の結果
    // （acc=418 → 418*3+1000=2254=0x8ce）を engine オラクルと比較する。
    // 生成コードは immutable な `let _w2m_mem_data = rt.mem.data`（再読込なし）。
    {
      id: "E63-callfree-loop-v128",
      fixture: "E63",
      title: "call-free v128 memory loop with immutable data binding (i32 checksum)",
      bytes: e2e_e63_callfree_loop_bytes(),
      mode: Strict,
      arg_specs: ["i32:0x00000004", "i32:0x00000000", "i32:0x00000080"],
      expected_status: "ok",
      expected_value: "i32:0x000008ce",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E63-grow-call-v128: 直接 call した callee が memory.grow し、caller が
    // 新ページへ v128.store と v128.load、旧ページの v128.load を畳む。
    // Phase 7-bulk で memory.grow は SSA 適格。callee・caller とも strict SSA で
    // call 直後に `_w2m_mem_data = rt.mem.data` を再読込する。
    {
      id: "E63-grow-call-v128",
      fixture: "E63",
      title: "memory.grow callee followed by v128 store/load on new memory (i64 checksum)",
      bytes: e2e_e63_grow_call_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xde20d6ad7480ccdd",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E63-grow-callee-v128: callee が memory.grow 後に新メモリ[0..3] を scalar store
    // し、caller が call 直後の v128.load(0) で新データを読む。旧 data を掴んだ
    // ままだと grow 前の P1 が見えて不一致になる（決定的な再読込検証）。
    // Phase 7-bulk で callee も SSA 適格。
    {
      id: "E63-grow-callee-v128",
      fixture: "E63",
      title: "grow-and-store callee followed by caller v128.load reads new memory",
      bytes: e2e_e63_grow_callee_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xd4eb6fa69214e48e",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E63-indirect-grow-v128: 同じ grow callee を call_indirect 経由で呼ぶ。
    // call_indirect 直後の再読込も同じチェックサムで固定する。Phase 7-bulk で
    // callee も SSA 適格。
    {
      id: "E63-indirect-grow-v128",
      fixture: "E63",
      title: "call_indirect grow-and-store callee followed by caller v128.load reads new memory",
      bytes: e2e_e63_indirect_grow_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xd4eb6fa69214e48e",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E64-bulk-init-fill-copy: Phase 7-bulk（memory.init/data.drop/memory.fill/
    // 重なり memory.copy/memory.size/grow）の成功経路。期待値は engine オラクル
    // と runner の両方で一致させる（初期値は oracle 実測で確定）。
    {
      id: "E64-bulk-init-fill-copy",
      fixture: "E64",
      title: "strict bulk memory init/data.drop/fill/overlapping copy and memory.size/grow",
      bytes: e2e_e64_bulk_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0xb1afafb1",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E64-bulk-init-oob-trap: memory.init の src+len が data segment を超える。
    {
      id: "E64-bulk-init-oob-trap",
      fixture: "E64",
      title: "memory.init out-of-bounds data segment traps",
      bytes: e2e_e64_init_oob_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E64-bulk-data-drop-trap: data.drop 済みセグメントへの memory.init は trap。
    {
      id: "E64-bulk-data-drop-trap",
      fixture: "E64",
      title: "memory.init after data.drop traps as out of bounds",
      bytes: e2e_e64_data_drop_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E64-bulk-copy-boundary: 最終有効位置・末尾ちょうど（65536）での長さ 0。
    {
      id: "E64-bulk-copy-boundary",
      fixture: "E64",
      title: "memory.fill/copy last valid byte and zero-length at end succeed",
      bytes: e2e_e64_copy_boundary_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0xb4b4b4b4",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E64-bulk-copy-oob-trap: dst+len が 1 ページ境界を 1B 超える。
    {
      id: "E64-bulk-copy-oob-trap",
      fixture: "E64",
      title: "memory.copy one byte over the page boundary traps",
      bytes: e2e_e64_copy_oob_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E64-grow-v128-reload: 同一関数の memory.grow 後も新ページの v128.store/load
    // が新配列を参照する（data 束縛の再読込）。
    {
      id: "E64-grow-v128-reload",
      fixture: "E64",
      title: "same-function memory.grow reloads v128 memory data binding",
      bytes: e2e_e64_grow_v128_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x0000002a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E64-grow-fail: max=1 の memory への grow(1) は trap せず -1 を返す。
    {
      id: "E64-grow-fail",
      fixture: "E64",
      title: "memory.grow at max returns -1 without trapping",
      bytes: e2e_e64_grow_fail_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0xffffffff",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E65-ref-null-func-isnull: ref.null funcref/externref と ref.is_null。
    {
      id: "E65-ref-null-func-isnull",
      fixture: "E65",
      title: "strict ref.null/ref.is_null for funcref and externref",
      bytes: e2e_e65_ref_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000002",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E65-table-ops: table.get/set/size/grow/fill/copy と call_indirect。
    {
      id: "E65-table-ops",
      fixture: "E65",
      title: "strict table get/set/size/grow/fill/copy with call_indirect checksum",
      bytes: e2e_e65_table_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000045",
      expected_ssa_functions: 3,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E65-table-init-elem-drop: passive elem の table.init と elem.drop。
    {
      id: "E65-table-init-elem-drop",
      fixture: "E65",
      title: "strict table.init from passive elem and elem.drop",
      bytes: e2e_e65_table_init_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x0000000c",
      expected_ssa_functions: 3,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E65-elem-drop-trap: elem.drop 済みセグメントへの table.init は trap。
    {
      id: "E65-elem-drop-trap",
      fixture: "E65",
      title: "table.init after elem.drop traps as out of bounds",
      bytes: e2e_e65_elem_drop_trap_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E65-table-get-oob-trap: table.get index 5 (table min=1)。
    {
      id: "E65-table-get-oob-trap",
      fixture: "E65",
      title: "table.get out of bounds traps with table access message",
      bytes: e2e_e65_table_get_oob_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E65-table-set-oob-trap: table.set index 1 (table min=1)。
    {
      id: "E65-table-set-oob-trap",
      fixture: "E65",
      title: "table.set out of bounds traps with table access message",
      bytes: e2e_e65_table_set_oob_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E65-table-fill-oob-trap: table.fill dst=1 len=1 (table min=1)。
    {
      id: "E65-table-fill-oob-trap",
      fixture: "E65",
      title: "table.fill out of bounds traps",
      bytes: e2e_e65_table_fill_oob_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E65-table-grow-fail: max=1 の table への grow(1) は -1（trap しない）。
    {
      id: "E65-table-grow-fail",
      fixture: "E65",
      title: "table.grow at max returns -1 without trapping",
      bytes: e2e_e65_table_grow_fail_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0xffffffff",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E66-multi-call-direct: 多値結果の直接 call（タプル束縛）。
    {
      id: "E66-multi-call-direct",
      fixture: "E66",
      title: "strict direct call with multi-value results and tuple let",
      bytes: e2e_e66_multi_call_direct_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x0000001f",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E66-multi-call-indirect: 多値結果の call_indirect。
    {
      id: "E66-multi-call-indirect",
      fixture: "E66",
      title: "strict call_indirect with multi-value results",
      bytes: e2e_e66_multi_call_indirect_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000007",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E66-multi-partial-drop: 多値結果の片方だけ使用（`_` パターン）。
    {
      id: "E66-multi-partial-drop",
      fixture: "E66",
      title: "strict multi-value call with unused result uses wildcard pattern",
      bytes: e2e_e66_multi_partial_drop_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000005",
      expected_ssa_functions: 2,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E67-atomic-load-store: shared memory 上の atomic load/store 14 命令。
    {
      id: "E67-atomic-load-store",
      fixture: "E67",
      title: "strict atomic load/store 14 commands on shared memory",
      bytes: e2e_e67_load_store_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xb5bfc9d57999ebed",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E67-atomic-rmw: shared memory 上の atomic RMW/xchg 42 命令。
    {
      id: "E67-atomic-rmw",
      fixture: "E67",
      title: "strict atomic RMW/xchg 42 commands on shared memory",
      bytes: e2e_e67_rmw_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x60dd5decb045efda",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E67-atomic-cmpxchg: shared memory 上の atomic cmpxchg 7 命令（一致・不一致）。
    {
      id: "E67-atomic-cmpxchg",
      fixture: "E67",
      title: "strict atomic cmpxchg 7 commands with mask/truncation on shared memory",
      bytes: e2e_e67_cmpxchg_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x1326394d9310221a",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E67-atomic-wait-notify-fence: wait32/wait64/notify/fence の契約。
    {
      id: "E67-atomic-wait-notify-fence",
      fixture: "E67",
      title: "strict atomic wait/notify/fence contract on shared memory",
      bytes: e2e_e67_wait_notify_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x0000000000000006",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E67-atomic-trap-unaligned: 自然アラインメント違反の実行時 trap。
    {
      id: "E67-atomic-trap-unaligned",
      fixture: "E67",
      title: "strict atomic load at misaligned effective address traps unaligned",
      bytes: e2e_e67_unaligned_trap_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:unaligned_atomic",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E67-atomic-trap-oob: atomic load の OOB trap。
    {
      id: "E67-atomic-trap-oob",
      fixture: "E67",
      title: "strict atomic load out of bounds traps",
      bytes: e2e_e67_oob_trap_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "trap",
      expected_value: "trap:out_of_bounds",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
    // E67-atomic-unshared: unshared memory 上の atomic（wait を除く）。
    {
      id: "E67-atomic-unshared",
      fixture: "E67",
      title: "strict atomic ops on unshared memory match engine",
      bytes: e2e_e67_unshared_bytes(),
      mode: Strict,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x122436489fe62dc5",
      expected_ssa_functions: 1,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: None,
    },
  ]
}
