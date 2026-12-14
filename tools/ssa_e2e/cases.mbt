///|
/// fixtures E（docs/ssa/fixtures.md §7.2）の定義。
///
/// Phase 4 の実装範囲（design.md §9, §12, §15 と phase4-plan）に合わせた区分:
/// - E01-E03, E06-E09: strict SSA で生成し native 実行（ssa_functions=1/fallback=0）。
/// - E04/E05: i64.const は Phase 4 で lower 対象になったため strict SSA で
///   生成・実行し、ビット保持をオラクルと比較する（Phase 2a/3 は fallback だった）。
/// - E10: Phase 4 で i32.rem_s が SSA 対象になったため strict 実行
///   （7 % 2 = 1）。未対応命令の代表は `f32.const`（i32 シグネチャのまま
///   デコード可能な float 命令）へ差し替え、strict 拒否と非 strict フォールバックの
///   2 変種を維持する。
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
    // E10 (strict 拒否変種): 未対応命令の代表は f32.const（Phase 4 の
    // ホワイトリスト外。i32 シグネチャなので型ゲートの type:f32 にはならない）。
    // f() = { f32.const 0; drop; 1 } は f32.const@0 で不適格。
    {
      id: "E10-strict",
      fixture: "E10",
      title: "strict rejects f32.const (no generated output)",
      bytes: e2e_module([], [0x7F], [0], [
        0x43, 0x00, 0x00, 0x00, 0x00, 0x1A, 0x41, 1,
      ]),
      mode: StrictReject,
      arg_specs: [],
      expected_status: "error",
      expected_value: "error",
      expected_ssa_functions: 0,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: Some("f32.const@0"),
    },
    // E10 (fallback 変種): 非 strict は Legacy 生成。f32.const を drop して 1 を返す。
    {
      id: "E10-fallback",
      fixture: "E10",
      title: "non-strict fallback executes legacy f32.const (1)",
      bytes: e2e_module([], [0x7F], [0], [
        0x43, 0x00, 0x00, 0x00, 0x00, 0x1A, 0x41, 1,
      ]),
      mode: Fallback,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000001",
      expected_ssa_functions: 0,
      expected_fallback: 1,
      expected_reason: Some("f32.const@0"),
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
  ]
}
