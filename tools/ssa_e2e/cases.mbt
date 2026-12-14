///|
/// fixtures E（docs/ssa/fixtures.md §7.2）の定義。
///
/// Phase 2a の実装範囲（design.md §9, §12, §15）に合わせた現在の区分:
/// - E01-E03, E06-E09: strict SSA で生成し native 実行（ssa_functions=1/fallback=0）。
/// - E04/E05: i64.const は Phase 2/4 送りのため、非 strict フォールバック
///   （Legacy 生成）で native 実行し、意味論とビット保持をオラクルと比較する。
/// - E10: strict 拒否（TranspileError・生成物なし）と非 strict フォールバック
///   （Legacy 生成で 7%2=1）の 2 変種。i32.div_s は Phase 2a で SSA 対応になった
///   ため、未対応命令の代表を `i32.rem_s` に変更した。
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
    // E04: A11 の i64.const 5（Phase 2 ゲーティング → Legacy 生成で実行）
    {
      id: "E04",
      fixture: "E04",
      title: "i64.const 5 via fallback (lower bits)",
      bytes: e2e_module([], [0x7E], [0], [0x42, 5]),
      mode: Fallback,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0x0000000000000005",
      expected_ssa_functions: 0,
      expected_fallback: 1,
      expected_reason: Some("i64.const@0"),
      expected_error: None,
    },
    // E05: A12 の i64.const -1（bit 0xFFFF...F の保持）
    {
      id: "E05",
      fixture: "E05",
      title: "i64.const -1 via fallback (all bits set)",
      bytes: e2e_module([], [0x7E], [0], [0x42, 0x7F]),
      mode: Fallback,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i64:0xffffffffffffffff",
      expected_ssa_functions: 0,
      expected_fallback: 1,
      expected_reason: Some("i64.const@0"),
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
    // E10 (strict 変種): rem_s は未対応命令。strict は TranspileError。
    {
      id: "E10-strict",
      fixture: "E10",
      title: "strict rejects rem_s (no generated output)",
      bytes: e2e_module([], [0x7F], [0], [0x41, 7, 0x41, 2, 0x6F]),
      mode: StrictReject,
      arg_specs: [],
      expected_status: "error",
      expected_value: "error",
      expected_ssa_functions: 0,
      expected_fallback: 0,
      expected_reason: None,
      expected_error: Some("i32.rem_s@2"),
    },
    // E10 (fallback 変種): 非 strict は Legacy 生成。f() = 7 % 2 = 1。
    {
      id: "E10-fallback",
      fixture: "E10",
      title: "non-strict fallback executes legacy rem_s (7 % 2 = 1)",
      bytes: e2e_module([], [0x7F], [0], [0x41, 7, 0x41, 2, 0x6F]),
      mode: Fallback,
      arg_specs: [],
      expected_status: "ok",
      expected_value: "i32:0x00000001",
      expected_ssa_functions: 0,
      expected_fallback: 1,
      expected_reason: Some("i32.rem_s@2"),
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
  ]
}
