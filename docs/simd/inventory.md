# 標準固定幅 Wasm SIMD 命令インベントリ（S0）

> **これは S0（対象と基準の固定）の成果物である。以下の §2 は S0 時点の実測（historical）で、**
> **現在の実装状態は冒頭の S3 注記と命令表・§4/§6.3 を正とする。**
> **S5b 完了時点: 236 命令のうち 236 命令を実装済み（236/236、未実装 0）**。
> S6（公式テスト適合）・S7（実測高速化）・S8（対象環境検証）は別途判定する。
> 未実装の命令は 0 件（236/236 実装済み）。「実装済み」は SSA strict 経路の decode/検証/SSA/lower/native 実行を指し、
> Legacy の scalar 経路は明示エラー（未実装列）。v128 の global は Phase 7 まで明示エラー。
> 将来の実装対象を固定するための台帳であり、対応状況の報告ではない。

- 対象: WebAssembly 標準固定幅 128-bit SIMD（`0xFD` prefix、subopcode `0x00`–`0xFF`）
- 対象外: Relaxed SIMD（subopcode `0x100`–`0x113`）、通常スカラーコードの自動ベクトル化、
  atomic（Phase 8 の 67 件とは別集計）
- 基準ツリー: `feat/simd` / base **`c7585c24af7c2a843d7b6b8dfbc31e0fb9e4b39b`**（Phase 4 マージ後の main）。旧 base `99918fc` の実測は historical。
- 作成日: 2026-12-14（Asia/Tokyo）
- 仕様版: WebAssembly/spec tag `wg-2.0` = `fffc6e12fa454e475455a7b58d3b5dc343980c10`（2025-08-28）
- 機械可読表: `docs/simd/inventory.tsv` / 生成: `tools/simd_spec/gen_inventory.py` /
  検査: `tools/simd_spec/check_table.py`

## 1. 固定した版と取得方法

| 対象 | 固定した版 | SHA / 識別子 | 取得方法 |
|---|---|---|---|
| WebAssembly 仕様（固定幅 SIMD を含む） | spec tag `wg-2.0` | `fffc6e12fa454e475455a7b58d3b5dc343980c10` | GitHub `WebAssembly/spec` を tag 指定で取得 |
| 公式 spec tests | 同 tag の `test/core/simd/` 58 ファイル | 各ファイルの git blob SHA をタグと照合（58/58 一致） | raw.githubusercontent.com から取得し `spec_test_manifest.tsv` に SHA-256 を記録 |
| SIMD binary encoding の一次資料 | `WebAssembly/simd` 最終 commit | `a78b98a6899c9e91a13095e560767af6e99d98fd`（2021-11-16） | `proposals/simd/BinarySIMD.md` |
| 仕様の実装側の裏取り | spec `interpreter/binary/decode.ml` | 上記 tag 内 | 0xFD 節の集合一致を確認 |
| wast2json（既存 CI と同じ） | wabt `1.0.42` | release archive `SHA-256 84895407a6bbb80e918f33b16b2fb2206021c150b6bc9ff6f761263a745ab131` | GitHub release |
| 参照実行系（第1候補） | Node.js `v26.15.0`（V8） | 環境実測。S6 で CI 側も固定する | 既存 `tools/roundtrip` の engine オラクル |
| 参照実行系（第2候補） | Wasmtime | **未固定（未取得）** | S6 で公式 release の版と SHA-256 を固定する。S0 では使わない |
| 既存 wasm5 オラクル | commit `1be897d99a4f71c0027eb809883bcf6182076dae`（v0.1.1） | **SIMD 対応は未確認** | SIMD の参照系には使わない（S6 で確認） |
| MoonBit | `moon 0.1.20261207 (454d7df) / moonc v1.0.0-rc2+ca74ebe6d` | 環境実測 | V128 / core/simd の API 確認（`constraints.md`） |

- 仕様文書（W3C）: [WebAssembly Core Specification 2.0](https://www.w3.org/TR/wasm-core-2/)
  （2026-12-14 時点で **W3C Candidate Recommendation Draft**、2026-12-11 付）。
- spec の `main`（`c92c47aa986f7e88a1bf355a17aaeeaa401f23ca`）は Relaxed SIMD を含むため、**固定幅 SIMD の対象版には使わない**。
  `wg-2.0` の `decode.ml` には `0x100` 以降の relaxed opcode が存在しないことを確認済み。

## 2. 現状の再確認（実測、base c7585c24af7c2a843d7b6b8dfbc31e0fb9e4b39b。probe は HEAD と base の ancestor 関係を assert し、出力を `docs/simd/evidence/current_state.txt` に保存）

過去の棚卸し（`docs/ssa/inventory.md` Q1）の「V128 値型のみ読み取り可能・0xFD は拒否」は
**現在も事実として成立**している。以下は 2026-12-14 に本 worktree で再実行した結果である。

実行（リポジトリルート。出力は `docs/simd/evidence/current_state.txt` にコミットされる）:

```bash
export PATH="$HOME/.moon/bin:$PATH"
bash tools/simd_spec/probe_current_state.sh
```

probe は `BASE_SHA=c7585c24af7c2a843d7b6b8dfbc31e0fb9e4b39b` が HEAD の ancestor であることを assert した上で以下を出力する。

```text
$ git merge-base --is-ancestor c7585c24af7c2a843d7b6b8dfbc31e0fb9e4b39b HEAD && echo "base-ok: c7585c24af7c2a843d7b6b8dfbc31e0fb9e4b39b (ancestor)"

$ grep -n '0xFD' decoder.mbt            # 0 件（exit 1）
$ grep -n '0xFC\|0xFE' decoder.mbt
474:      0xFC => {
517:      0xFE => {
# 0xFC / 0xFE は read_u32()（符号なし LEB128）で sub-opcode を読む。
# 0xFD の分岐は存在せず、外側の `_ => raise DecodeError(...)` に落ちる（decoder.mbt:601）。

$ python3 - <<'EOF'  （V128 と Instr variant の確認）
ast.mbt:8   V128
decoder.mbt:175   0x7B => V128
Instr variants: 273 / SIMD・V128・Lane variant: 8
EOF
```

`tools/simd_spec/probe_current_state.sh`（最小 Wasm を生成して実 CLI に通す）:

```text

```

再現コマンド:

```bash
export PATH="$HOME/.moon/bin:$PATH"
tools/simd_spec/probe_current_state.sh
```

- **V128 値型**: 関数型 `(v128) -> (v128)` のモジュールは `Decoded:` まで到達する（読み取り可能）。
- **0xFD 命令（S0 時点の実測）**: `v128.const` を含むモジュールは `error: unsupported opcode 0x253 at 24` で拒否された。
  現在は 0xFD の LEB128 分岐と S1〜S5b の 236 命令すべてを実装済み（下表・§6）。
  （メッセージの `0x253` は opcode 253 = 0xFD を 10 進 Int として保持した値の表示。）
  0xFD は prefix の段階で拒否され、subopcode の LEB128 は読まれない。
- **LEB128 経路**: 符号なし LEB128 の読み取りは `Reader::read_u32`（decoder.mbt:37）。
  `read_memarg`（decoder.mbt:223）も align/offset をそれぞれ `read_u32` で読む。
  S1 では `0xFD` の分岐を追加し、この `read_u32` で subopcode を読む。
- **対照実験**: 同じモジュール形状で `i32.const; drop` は `Decoded:` になる。したがって上の拒否は
  セクション不整合による偽陽性ではない。
- **CLI の終了コード**: Legacy の CLI は decode エラーでも exit 0（design §15-3）である。
  上の PASS 判定は終了コードではなくメッセージで行っている。
- `Instr` enum は 273 variant（SIMD 系 8: V128Const / V128Xor / V128ExtractLane / V128ReplaceLane /
  V128Splat / V128Bitmask / V128AllTrue / V128AnyTrue）。mnemonic 表も 273 件。

**S0 時点の事実と現在の実装状態**:
- S0 時点: V128 値型は decode 可能、0xFD 命令は decode 不能、SSA の `SType::V128` はあるが op/constant/lower は未対応だった。
- 現在（S1〜S5b）: 0xFD の 236 命令すべてを SSA strict 経路で実装し、decode/検証/SSA/lower/native 実行を確認済み（§6）。
  Legacy 経路は v128 型・SIMD 命令を明示エラーにする。

## 3. 表の生成方法と機械検査

- 正となる opcode 集合は `tools/simd_spec/upstream_simd_opcodes.tsv`（236 行）。
  `BinarySIMD.md` の表から命令名・subopcode・即値を抽出し、spec `wg-2.0` の
  `interpreter/binary/decode.ml` の 0xFD 節から抽出した集合と **完全一致**することを確認した。
  - `BinarySIMD.md` SHA-256: `4893054033ab64fe88d9595f9ff438a1c9ff14b68697a04bb9445e9bf6d73cb0`
  - `wg-2.0` `interpreter/binary/decode.ml` SHA-256: `9773379d95e2fe6817ab2362b24023493c3909ec53647c7ce439caf67ccd11a7`
- subopcode は **`0xFD` の直後に置かれる符号なし LEB128** として扱う。1 バイト固定ではない。
  表の `subopcode` 列は `0x00`–`0xFF` の値、`leb128_bytes` 列は実際のバイト列である
  （`0x80` 以上は 2 バイト。例: `0x80` → `0x80 0x01`）。
- 公式 spec tests のファイル一覧・SHA-256 は `tools/simd_spec/spec_test_manifest.tsv`。
  58 ファイルすべてで git blob SHA が固定 tag の GitHub API 応答と一致した。
- 各命令がどの spec test ファイルに現れるかは `tools/simd_spec/upstream_simd_tests.tsv`
  （mnemonic のテキスト出現に基づく機械的な対応。ケース ID ではない）。
- MoonBit API との対応は `tools/simd_spec/moonbit_api.tsv`。これは **MoonBit のライブラリに
  相当 API がある**ことの記録であり、wasm2moon の実装状況ではない。
- 検査: `python3 tools/simd_spec/check_table.py`。総数・重複・欠落・LEB128・即値・
  TSV と Markdown の一致を検査する。

### 3.1 検査結果（2026-12-14 実測）

```text
$ python3 tools/simd_spec/check_table.py
S0 SIMD inventory check
  total commands          : 236
  duplicate mnemonics     : 0
  duplicate subopcodes    : 0
  missing vs upstream     : 0
  extra vs upstream       : 0
  unused subopcode holes  : 20
  LEB128 1-byte / 2-byte  : 128 / 108
  memory-effect commands  : 22
  status columns          : all 未実装 (5 columns x 236)
  spec tests              : 58 files, 24281 assert_return / 54 assert_trap
  markdown rows           : 236 (row-for-row match)
RESULT: PASS (total=236, duplicates=0, missing=0, extra=0)
```

検査器の負例（有効性確認）:

- 1 行削除 → `FAIL: expected 236 rows, got 235`（exit 1）
- 1 行複製 → `FAIL: duplicate mnemonic`（exit 1）
- Markdown の状態を `対応済み` に改変 → `FAIL: markdown drift for v128.const`（exit 1）

## 4. 集計

- **命令総数: 236**（subopcode `0x00`–`0xFF` のうち、仕様で未使用の
  20 スロットを除く）
- 未使用 subopcode 20 件: 0x9a, 0xa2, 0xa5, 0xa6, 0xaf, 0xb0, 0xb2, 0xb3, 0xb4, 0xbb, 0xc2, 0xc5, 0xc6, 0xcf, 0xd0, 0xd2, 0xd3, 0xd4, 0xe2, 0xee
- LEB128 長: 1 バイト 128 件 / 2 バイト 108 件
- メモリ効果を持つ命令: 22 件（load 17 / store 5）
- lane index 即値を持つ命令: 23 件（extract/replace 14、load/store lane 8、
  shuffle 1 は 16 個の lane index）
- 実装状態: S1〜S5b で 236 命令（整数 SIMD 178 + float 演算・丸め・splat/lane 36 + float 比較 12 + 変換 10）を実装。残り 0 件は
  decode / 検証 / SSA / scalar / native の全列が未実装
- テスト ID: 各 subopcode に `SIMD-OP-0xNN` を予約。実装済み 236 命令は E41〜E58 で実行比較し、
  残りは未作成（表の `テストID` 列が正）。

### 4.1 分類内訳

| 分類 | 件数 |
|---|---:|
| メモリ load | 13 |
| メモリ load lane | 4 |
| メモリ store | 1 |
| メモリ store lane | 4 |
| v128.const | 1 |
| lane 操作 | 22 |
| v128 論理 | 6 |
| bool/bitmask | 9 |
| 整数比較 | 36 |
| 浮動小数点比較 | 12 |
| 整数算術 | 11 |
| 整数飽和加減 | 8 |
| 整数 min/max | 12 |
| 丸め平均 | 2 |
| 整数 abs/neg | 8 |
| popcnt | 1 |
| Q15 | 1 |
| dot | 1 |
| narrow | 4 |
| extend | 12 |
| extmul | 12 |
| extadd_pairwise | 4 |
| シフト | 12 |
| 浮動小数点算術 | 8 |
| sqrt | 2 |
| 浮動小数点丸め | 8 |
| 浮動小数点 min/max/pmin/pmax | 8 |
| 浮動小数点 abs/neg | 4 |
| 変換 | 10 |

### 4.2 即値の形

| immediate_kind | 件数 |
|---|---:|
| bytes16 | 1 |
| lane16 | 3 |
| lane2 | 4 |
| lane4 | 4 |
| lane8 | 3 |
| memarg | 14 |
| memarg_lane16 | 2 |
| memarg_lane2 | 2 |
| memarg_lane4 | 2 |
| memarg_lane8 | 2 |
| none | 198 |
| shuffle16 | 1 |

### 4.3 公式 spec tests の規模（wg-2.0、58 ファイル）

| 種別 | 件数 |
|---|---:|
| assert_return | 24281 |
| assert_trap | 54 |
| assert_invalid | 669 |
| assert_malformed | 510 |

注意: `assert_invalid` / `assert_malformed` は validation / decode の負例であり、
現在の wasm2moon には Wasm validation 層がない（`docs/ssa/inventory.md` Q16）。
S6 では assert_return / assert_trap と、invalid/malformed を別集計する。

## 5. 命令表

凡例:
- `subopcode` は `0xFD` の後の符号なし LEB128 値。2 バイトになる値は括弧内に実バイトを併記。
- `memarg` は `align:u32`（LEB128）と `offset:u32`（LEB128）の 2 フィールド。
  lane index / 16 バイト定数 / shuffle の 16 lane index は即値バイト列である。
- 入力型・出力型は Wasm のスタック型（`i32, v128` は「address が先、値が後」）。
- `メモリ効果` の `読`/`書` はバイト数。`trap` は `条件（OOB）` のみ。
- `decode` / `検証` / `SSA` / `scalar` / `native` は実装状況。`S1`〜`S5` は実装・実行確認済み、
  他は未実装（Legacy の scalar 経路は SIMD を明示エラーにするため `scalar` は未実装のまま）。
- `仕様テスト` は固定 tag の spec test ファイルのうち mnemonic を含むファイル数。

| # | 命令 | subopcode (LEB128) | 即値 | 入力型 | 出力型 | メモリ効果 | trap | decode | 検証 | SSA | scalar | native | テストID | 分類 | 仕様テスト |
|---:|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---:|
| 1 | `v128.load` | 0x00 | memarg (align, offset) | i32 | v128 | 読 16B | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E48 (実装済み・実行比較) | メモリ load | 13 |
| 2 | `v128.load8x8_s` | 0x01 | memarg (align, offset) | i32 | v128 | 読 8B (拡張) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 2 |
| 3 | `v128.load8x8_u` | 0x02 | memarg (align, offset) | i32 | v128 | 読 8B (拡張) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 2 |
| 4 | `v128.load16x4_s` | 0x03 | memarg (align, offset) | i32 | v128 | 読 8B (拡張) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 2 |
| 5 | `v128.load16x4_u` | 0x04 | memarg (align, offset) | i32 | v128 | 読 8B (拡張) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 2 |
| 6 | `v128.load32x2_s` | 0x05 | memarg (align, offset) | i32 | v128 | 読 8B (拡張) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 2 |
| 7 | `v128.load32x2_u` | 0x06 | memarg (align, offset) | i32 | v128 | 読 8B (拡張) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 2 |
| 8 | `v128.load8_splat` | 0x07 | memarg (align, offset) | i32 | v128 | 読 1B (splat) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 2 |
| 9 | `v128.load16_splat` | 0x08 | memarg (align, offset) | i32 | v128 | 読 2B (splat) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 2 |
| 10 | `v128.load32_splat` | 0x09 | memarg (align, offset) | i32 | v128 | 読 4B (splat) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 2 |
| 11 | `v128.load64_splat` | 0x0a | memarg (align, offset) | i32 | v128 | 読 8B (splat) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 2 |
| 12 | `v128.store` | 0x0b | memarg (align, offset) | i32, v128 | - | 書 16B | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E48 (実装済み・実行比較) | メモリ store | 9 |
| 13 | `v128.const` | 0x0c | 16 バイト | - | v128 | なし | なし | S1 | S1 | S1 | 未実装 | S1 | E41 (実装済み・実行比較) | v128.const | 58 |
| 14 | `i8x16.shuffle` | 0x0d | 16× lane index 0..31 | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E51 (実装済み・実行比較) | lane 操作 | 1 |
| 15 | `i8x16.swizzle` | 0x0e | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E51 (実装済み・実行比較) | lane 操作 | 3 |
| 16 | `i8x16.splat` | 0x0f | なし | i32 | v128 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 2 |
| 17 | `i16x8.splat` | 0x10 | なし | i32 | v128 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 2 |
| 18 | `i32x4.splat` | 0x11 | なし | i32 | v128 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 2 |
| 19 | `i64x2.splat` | 0x12 | なし | i64 | v128 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 2 |
| 20 | `f32x4.splat` | 0x13 | なし | f32 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | lane 操作 | 2 |
| 21 | `f64x2.splat` | 0x14 | なし | f64 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | lane 操作 | 2 |
| 22 | `i8x16.extract_lane_s` | 0x15 | lane 0..15 | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 5 |
| 23 | `i8x16.extract_lane_u` | 0x16 | lane 0..15 | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 1 |
| 24 | `i8x16.replace_lane` | 0x17 | lane 0..15 | v128, i32 | v128 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 1 |
| 25 | `i16x8.extract_lane_s` | 0x18 | lane 0..7 | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 2 |
| 26 | `i16x8.extract_lane_u` | 0x19 | lane 0..7 | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 1 |
| 27 | `i16x8.replace_lane` | 0x1a | lane 0..7 | v128, i32 | v128 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 1 |
| 28 | `i32x4.extract_lane` | 0x1b | lane 0..3 | v128 | i32 | なし | なし | S1 | S1 | S1 | 未実装 | S1 | E41 (実装済み・実行比較) | lane 操作 | 3 |
| 29 | `i32x4.replace_lane` | 0x1c | lane 0..3 | v128, i32 | v128 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 1 |
| 30 | `i64x2.extract_lane` | 0x1d | lane 0..1 | v128 | i64 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 3 |
| 31 | `i64x2.replace_lane` | 0x1e | lane 0..1 | v128, i64 | v128 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | lane 操作 | 1 |
| 32 | `f32x4.extract_lane` | 0x1f | lane 0..3 | v128 | f32 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | lane 操作 | 2 |
| 33 | `f32x4.replace_lane` | 0x20 | lane 0..3 | v128, f32 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | lane 操作 | 1 |
| 34 | `f64x2.extract_lane` | 0x21 | lane 0..1 | v128 | f64 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | lane 操作 | 2 |
| 35 | `f64x2.replace_lane` | 0x22 | lane 0..1 | v128, f64 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | lane 操作 | 1 |
| 36 | `i8x16.eq` | 0x23 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 3 |
| 37 | `i8x16.ne` | 0x24 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 38 | `i8x16.lt_s` | 0x25 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 39 | `i8x16.lt_u` | 0x26 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 40 | `i8x16.gt_s` | 0x27 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 41 | `i8x16.gt_u` | 0x28 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 42 | `i8x16.le_s` | 0x29 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 43 | `i8x16.le_u` | 0x2a | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 44 | `i8x16.ge_s` | 0x2b | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 45 | `i8x16.ge_u` | 0x2c | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 46 | `i16x8.eq` | 0x2d | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 2 |
| 47 | `i16x8.ne` | 0x2e | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 48 | `i16x8.lt_s` | 0x2f | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 49 | `i16x8.lt_u` | 0x30 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 50 | `i16x8.gt_s` | 0x31 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 51 | `i16x8.gt_u` | 0x32 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 52 | `i16x8.le_s` | 0x33 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 53 | `i16x8.le_u` | 0x34 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 54 | `i16x8.ge_s` | 0x35 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 55 | `i16x8.ge_u` | 0x36 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 56 | `i32x4.eq` | 0x37 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 2 |
| 57 | `i32x4.ne` | 0x38 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 58 | `i32x4.lt_s` | 0x39 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 59 | `i32x4.lt_u` | 0x3a | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 60 | `i32x4.gt_s` | 0x3b | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 61 | `i32x4.gt_u` | 0x3c | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 62 | `i32x4.le_s` | 0x3d | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 63 | `i32x4.le_u` | 0x3e | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 64 | `i32x4.ge_s` | 0x3f | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 65 | `i32x4.ge_u` | 0x40 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 66 | `f32x4.eq` | 0x41 | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 2 |
| 67 | `f32x4.ne` | 0x42 | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 1 |
| 68 | `f32x4.lt` | 0x43 | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 1 |
| 69 | `f32x4.gt` | 0x44 | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 1 |
| 70 | `f32x4.le` | 0x45 | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 1 |
| 71 | `f32x4.ge` | 0x46 | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 1 |
| 72 | `f64x2.eq` | 0x47 | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 2 |
| 73 | `f64x2.ne` | 0x48 | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 1 |
| 74 | `f64x2.lt` | 0x49 | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 1 |
| 75 | `f64x2.gt` | 0x4a | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 1 |
| 76 | `f64x2.le` | 0x4b | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 1 |
| 77 | `f64x2.ge` | 0x4c | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 浮動小数点比較 | 1 |
| 78 | `v128.not` | 0x4d | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E51 (実装済み・実行比較) | v128 論理 | 3 |
| 79 | `v128.and` | 0x4e | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E51 (実装済み・実行比較) | v128 論理 | 3 |
| 80 | `v128.andnot` | 0x4f | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E51 (実装済み・実行比較) | v128 論理 | 1 |
| 81 | `v128.or` | 0x50 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E51 (実装済み・実行比較) | v128 論理 | 3 |
| 82 | `v128.xor` | 0x51 | なし | v128, v128 | v128 | なし | なし | S1 | S1 | S1 | 未実装 | S1 | E41 (実装済み・実行比較) | v128 論理 | 3 |
| 83 | `v128.bitselect` | 0x52 | なし | v128, v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E51 (実装済み・実行比較) | v128 論理 | 3 |
| 84 | `v128.any_true` | 0x53 | なし | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | bool/bitmask | 2 |
| 85 | `v128.load8_lane` | 0x54 | memarg + lane 0..15 | i32, v128 | v128 | 読 1B (lane) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load lane | 1 |
| 86 | `v128.load16_lane` | 0x55 | memarg + lane 0..7 | i32, v128 | v128 | 読 2B (lane) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load lane | 1 |
| 87 | `v128.load32_lane` | 0x56 | memarg + lane 0..3 | i32, v128 | v128 | 読 4B (lane) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load lane | 1 |
| 88 | `v128.load64_lane` | 0x57 | memarg + lane 0..1 | i32, v128 | v128 | 読 8B (lane) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load lane | 1 |
| 89 | `v128.store8_lane` | 0x58 | memarg + lane 0..15 | i32, v128 | - | 書 1B (lane) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ store lane | 1 |
| 90 | `v128.store16_lane` | 0x59 | memarg + lane 0..7 | i32, v128 | - | 書 2B (lane) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ store lane | 1 |
| 91 | `v128.store32_lane` | 0x5a | memarg + lane 0..3 | i32, v128 | - | 書 4B (lane) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ store lane | 1 |
| 92 | `v128.store64_lane` | 0x5b | memarg + lane 0..1 | i32, v128 | - | 書 8B (lane) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ store lane | 1 |
| 93 | `v128.load32_zero` | 0x5c | memarg (align, offset) | i32 | v128 | 読 4B (zero 拡張) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 1 |
| 94 | `v128.load64_zero` | 0x5d | memarg (align, offset) | i32 | v128 | 読 8B (zero 拡張) | 条件（OOB） | S3 | S3 | S3 | 未実装 | S3 | E49 (実装済み・実行比較) | メモリ load | 1 |
| 95 | `f32x4.demote_f64x2_zero` | 0x5e | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 変換 | 1 |
| 96 | `f64x2.promote_low_f32x4` | 0x5f | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 変換 | 1 |
| 97 | `i8x16.abs` | 0x60 | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数 abs/neg | 1 |
| 98 | `i8x16.neg` | 0x61 | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数 abs/neg | 2 |
| 99 | `i8x16.popcnt` | 0x62 | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | popcnt | 1 |
| 100 | `i8x16.all_true` | 0x63 | なし | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | bool/bitmask | 4 |
| 101 | `i8x16.bitmask` | 0x64 | なし | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | bool/bitmask | 1 |
| 102 | `i8x16.narrow_i16x8_s` | 0x65 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | narrow | 1 |
| 103 | `i8x16.narrow_i16x8_u` | 0x66 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | narrow | 1 |
| 104 | `f32x4.ceil` | 0x67 | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点丸め | 1 |
| 105 | `f32x4.floor` | 0x68 | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点丸め | 1 |
| 106 | `f32x4.trunc` | 0x69 | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点丸め | 1 |
| 107 | `f32x4.nearest` | 0x6a | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点丸め | 1 |
| 108 | `i8x16.shl` | 0x6b | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | シフト | 2 |
| 109 | `i8x16.shr_s` | 0x6c | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | シフト | 2 |
| 110 | `i8x16.shr_u` | 0x6d | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | シフト | 1 |
| 111 | `i8x16.add` | 0x6e | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数算術 | 4 |
| 112 | `i8x16.add_sat_s` | 0x6f | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数飽和加減 | 2 |
| 113 | `i8x16.add_sat_u` | 0x70 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数飽和加減 | 1 |
| 114 | `i8x16.sub` | 0x71 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数算術 | 4 |
| 115 | `i8x16.sub_sat_s` | 0x72 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数飽和加減 | 1 |
| 116 | `i8x16.sub_sat_u` | 0x73 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数飽和加減 | 2 |
| 117 | `f64x2.ceil` | 0x74 | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点丸め | 1 |
| 118 | `f64x2.floor` | 0x75 | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点丸め | 1 |
| 119 | `i8x16.min_s` | 0x76 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数 min/max | 1 |
| 120 | `i8x16.min_u` | 0x77 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数 min/max | 1 |
| 121 | `i8x16.max_s` | 0x78 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数 min/max | 1 |
| 122 | `i8x16.max_u` | 0x79 | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 整数 min/max | 1 |
| 123 | `f64x2.trunc` | 0x7a | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点丸め | 1 |
| 124 | `i8x16.avgr_u` | 0x7b | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E52 (実装済み・実行比較) | 丸め平均 | 1 |
| 125 | `i16x8.extadd_pairwise_i8x16_s` | 0x7c | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extadd_pairwise | 1 |
| 126 | `i16x8.extadd_pairwise_i8x16_u` | 0x7d | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extadd_pairwise | 1 |
| 127 | `i32x4.extadd_pairwise_i16x8_s` | 0x7e | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extadd_pairwise | 1 |
| 128 | `i32x4.extadd_pairwise_i16x8_u` | 0x7f | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extadd_pairwise | 1 |
| 129 | `i16x8.abs` | 0x80 (0x80 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数 abs/neg | 1 |
| 130 | `i16x8.neg` | 0x81 (0x81 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数 abs/neg | 2 |
| 131 | `i16x8.q15mulr_sat_s` | 0x82 (0x82 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | Q15 | 1 |
| 132 | `i16x8.all_true` | 0x83 (0x83 0x01) | なし | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | bool/bitmask | 2 |
| 133 | `i16x8.bitmask` | 0x84 (0x84 0x01) | なし | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | bool/bitmask | 1 |
| 134 | `i16x8.narrow_i32x4_s` | 0x85 (0x85 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | narrow | 1 |
| 135 | `i16x8.narrow_i32x4_u` | 0x86 (0x86 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | narrow | 1 |
| 136 | `i16x8.extend_low_i8x16_s` | 0x87 (0x87 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 2 |
| 137 | `i16x8.extend_high_i8x16_s` | 0x88 (0x88 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 1 |
| 138 | `i16x8.extend_low_i8x16_u` | 0x89 (0x89 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 2 |
| 139 | `i16x8.extend_high_i8x16_u` | 0x8a (0x8a 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 1 |
| 140 | `i16x8.shl` | 0x8b (0x8b 0x01) | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | シフト | 1 |
| 141 | `i16x8.shr_s` | 0x8c (0x8c 0x01) | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | シフト | 2 |
| 142 | `i16x8.shr_u` | 0x8d (0x8d 0x01) | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | シフト | 1 |
| 143 | `i16x8.add` | 0x8e (0x8e 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数算術 | 3 |
| 144 | `i16x8.add_sat_s` | 0x8f (0x8f 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数飽和加減 | 2 |
| 145 | `i16x8.add_sat_u` | 0x90 (0x90 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数飽和加減 | 1 |
| 146 | `i16x8.sub` | 0x91 (0x91 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数算術 | 2 |
| 147 | `i16x8.sub_sat_s` | 0x92 (0x92 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数飽和加減 | 1 |
| 148 | `i16x8.sub_sat_u` | 0x93 (0x93 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数飽和加減 | 2 |
| 149 | `f64x2.nearest` | 0x94 (0x94 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点丸め | 1 |
| 150 | `i16x8.mul` | 0x95 (0x95 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数算術 | 2 |
| 151 | `i16x8.min_s` | 0x96 (0x96 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数 min/max | 1 |
| 152 | `i16x8.min_u` | 0x97 (0x97 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数 min/max | 1 |
| 153 | `i16x8.max_s` | 0x98 (0x98 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数 min/max | 1 |
| 154 | `i16x8.max_u` | 0x99 (0x99 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 整数 min/max | 1 |
| 155 | `i16x8.avgr_u` | 0x9b (0x9b 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E54 (実装済み・実行比較) | 丸め平均 | 1 |
| 156 | `i16x8.extmul_low_i8x16_s` | 0x9c (0x9c 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 157 | `i16x8.extmul_high_i8x16_s` | 0x9d (0x9d 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 158 | `i16x8.extmul_low_i8x16_u` | 0x9e (0x9e 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 159 | `i16x8.extmul_high_i8x16_u` | 0x9f (0x9f 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 160 | `i32x4.abs` | 0xa0 (0xa0 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数 abs/neg | 1 |
| 161 | `i32x4.neg` | 0xa1 (0xa1 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数 abs/neg | 1 |
| 162 | `i32x4.all_true` | 0xa3 (0xa3 0x01) | なし | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | bool/bitmask | 2 |
| 163 | `i32x4.bitmask` | 0xa4 (0xa4 0x01) | なし | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | bool/bitmask | 1 |
| 164 | `i32x4.extend_low_i16x8_s` | 0xa7 (0xa7 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 2 |
| 165 | `i32x4.extend_high_i16x8_s` | 0xa8 (0xa8 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 1 |
| 166 | `i32x4.extend_low_i16x8_u` | 0xa9 (0xa9 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 2 |
| 167 | `i32x4.extend_high_i16x8_u` | 0xaa (0xaa 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 1 |
| 168 | `i32x4.shl` | 0xab (0xab 0x01) | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | シフト | 1 |
| 169 | `i32x4.shr_s` | 0xac (0xac 0x01) | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | シフト | 2 |
| 170 | `i32x4.shr_u` | 0xad (0xad 0x01) | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | シフト | 1 |
| 171 | `i32x4.add` | 0xae (0xae 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数算術 | 5 |
| 172 | `i32x4.sub` | 0xb1 (0xb1 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数算術 | 3 |
| 173 | `i32x4.mul` | 0xb5 (0xb5 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数算術 | 3 |
| 174 | `i32x4.min_s` | 0xb6 (0xb6 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数 min/max | 1 |
| 175 | `i32x4.min_u` | 0xb7 (0xb7 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数 min/max | 1 |
| 176 | `i32x4.max_s` | 0xb8 (0xb8 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数 min/max | 1 |
| 177 | `i32x4.max_u` | 0xb9 (0xb9 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数 min/max | 1 |
| 178 | `i32x4.dot_i16x8_s` | 0xba (0xba 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | dot | 1 |
| 179 | `i32x4.extmul_low_i16x8_s` | 0xbc (0xbc 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 180 | `i32x4.extmul_high_i16x8_s` | 0xbd (0xbd 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 181 | `i32x4.extmul_low_i16x8_u` | 0xbe (0xbe 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 182 | `i32x4.extmul_high_i16x8_u` | 0xbf (0xbf 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 183 | `i64x2.abs` | 0xc0 (0xc0 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数 abs/neg | 1 |
| 184 | `i64x2.neg` | 0xc1 (0xc1 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数 abs/neg | 1 |
| 185 | `i64x2.all_true` | 0xc3 (0xc3 0x01) | なし | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | bool/bitmask | 1 |
| 186 | `i64x2.bitmask` | 0xc4 (0xc4 0x01) | なし | v128 | i32 | なし | なし | S2 | S2 | S2 | 未実装 | S2 | E43 (実装済み・実行比較) | bool/bitmask | 1 |
| 187 | `i64x2.extend_low_i32x4_s` | 0xc7 (0xc7 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 1 |
| 188 | `i64x2.extend_high_i32x4_s` | 0xc8 (0xc8 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 1 |
| 189 | `i64x2.extend_low_i32x4_u` | 0xc9 (0xc9 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 1 |
| 190 | `i64x2.extend_high_i32x4_u` | 0xca (0xca 0x01) | なし | v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extend | 1 |
| 191 | `i64x2.shl` | 0xcb (0xcb 0x01) | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | シフト | 1 |
| 192 | `i64x2.shr_s` | 0xcc (0xcc 0x01) | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | シフト | 1 |
| 193 | `i64x2.shr_u` | 0xcd (0xcd 0x01) | なし | v128, i32 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | シフト | 1 |
| 194 | `i64x2.add` | 0xce (0xce 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数算術 | 4 |
| 195 | `i64x2.sub` | 0xd1 (0xd1 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数算術 | 2 |
| 196 | `i64x2.mul` | 0xd5 (0xd5 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E55 (実装済み・実行比較) | 整数算術 | 2 |
| 197 | `i64x2.eq` | 0xd6 (0xd6 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 198 | `i64x2.ne` | 0xd7 (0xd7 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 199 | `i64x2.lt_s` | 0xd8 (0xd8 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 200 | `i64x2.gt_s` | 0xd9 (0xd9 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 201 | `i64x2.le_s` | 0xda (0xda 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 202 | `i64x2.ge_s` | 0xdb (0xdb 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E53 (実装済み・実行比較) | 整数比較 | 1 |
| 203 | `i64x2.extmul_low_i32x4_s` | 0xdc (0xdc 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 204 | `i64x2.extmul_high_i32x4_s` | 0xdd (0xdd 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 205 | `i64x2.extmul_low_i32x4_u` | 0xde (0xde 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 206 | `i64x2.extmul_high_i32x4_u` | 0xdf (0xdf 0x01) | なし | v128, v128 | v128 | なし | なし | S4 | S4 | S4 | 未実装 | S4 | E56 (実装済み・実行比較) | extmul | 1 |
| 207 | `f32x4.abs` | 0xe0 (0xe0 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 abs/neg | 3 |
| 208 | `f32x4.neg` | 0xe1 (0xe1 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 abs/neg | 1 |
| 209 | `f32x4.sqrt` | 0xe3 (0xe3 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | sqrt | 1 |
| 210 | `f32x4.add` | 0xe4 (0xe4 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点算術 | 1 |
| 211 | `f32x4.sub` | 0xe5 (0xe5 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点算術 | 1 |
| 212 | `f32x4.mul` | 0xe6 (0xe6 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点算術 | 2 |
| 213 | `f32x4.div` | 0xe7 (0xe7 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点算術 | 2 |
| 214 | `f32x4.min` | 0xe8 (0xe8 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 min/max/pmin/pmax | 3 |
| 215 | `f32x4.max` | 0xe9 (0xe9 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 min/max/pmin/pmax | 1 |
| 216 | `f32x4.pmin` | 0xea (0xea 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 min/max/pmin/pmax | 1 |
| 217 | `f32x4.pmax` | 0xeb (0xeb 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 min/max/pmin/pmax | 1 |
| 218 | `f64x2.abs` | 0xec (0xec 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 abs/neg | 1 |
| 219 | `f64x2.neg` | 0xed (0xed 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 abs/neg | 1 |
| 220 | `f64x2.sqrt` | 0xef (0xef 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | sqrt | 1 |
| 221 | `f64x2.add` | 0xf0 (0xf0 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点算術 | 2 |
| 222 | `f64x2.sub` | 0xf1 (0xf1 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点算術 | 2 |
| 223 | `f64x2.mul` | 0xf2 (0xf2 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点算術 | 2 |
| 224 | `f64x2.div` | 0xf3 (0xf3 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点算術 | 1 |
| 225 | `f64x2.min` | 0xf4 (0xf4 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 min/max/pmin/pmax | 1 |
| 226 | `f64x2.max` | 0xf5 (0xf5 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 min/max/pmin/pmax | 1 |
| 227 | `f64x2.pmin` | 0xf6 (0xf6 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 min/max/pmin/pmax | 1 |
| 228 | `f64x2.pmax` | 0xf7 (0xf7 0x01) | なし | v128, v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E57 (実装済み・実行比較) | 浮動小数点 min/max/pmin/pmax | 1 |
| 229 | `i32x4.trunc_sat_f32x4_s` | 0xf8 (0xf8 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 変換 | 3 |
| 230 | `i32x4.trunc_sat_f32x4_u` | 0xf9 (0xf9 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 変換 | 1 |
| 231 | `f32x4.convert_i32x4_s` | 0xfa (0xfa 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 変換 | 2 |
| 232 | `f32x4.convert_i32x4_u` | 0xfb (0xfb 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 変換 | 2 |
| 233 | `i32x4.trunc_sat_f64x2_s_zero` | 0xfc (0xfc 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 変換 | 1 |
| 234 | `i32x4.trunc_sat_f64x2_u_zero` | 0xfd (0xfd 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 変換 | 1 |
| 235 | `f64x2.convert_low_i32x4_s` | 0xfe (0xfe 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 変換 | 1 |
| 236 | `f64x2.convert_low_i32x4_u` | 0xff (0xff 0x01) | なし | v128 | v128 | なし | なし | S5 | S5 | S5 | 未実装 | S5 | E58 (実装済み・実行比較) | 変換 | 1 |

## 6. S1 の最小縦断（v128.const → v128.xor → i32x4.extract_lane）

対象: `v128.const` (`0xFD 0x0C` + 16B)、`v128.xor` (`0xFD 0x51`)、
`i32x4.extract_lane` (`0xFD 0x1B` + lane 0..3)。LEB128 subopcode の複数バイト経路
（例: `0xFD 0x80 0x01`）は S1 で「未対応 subopcode として明示拒否」までを検査する。

作業項目（見積りは 1 人日単位、レビュー・CI 待ちを除く）:

1. **decoder / AST**（0.5–1 日）
   - `decoder.mbt` に `0xFD => { let sub = self.read_u32(); ... }` を追加（`read_u32` は既存の
     符号なし LEB128。`0xFC`/`0xFE` と同じ経路）。
   - `ast.mbt` の `Instr` に最小 3 variant を追加。16 バイト定数は `Bytes` か
     `Array[Byte]`/`[16]Byte` 相当でビット保持。lane index は 0..3 を検証。
   - `instr_mnemonic.mbt` に 3 mnemonic を追加（265 → 268。既存の統計キー形式を壊さない）。
   - 負例: 0xFD 単独/途中終端、`0xFD 0x0C` の 15 バイト、lane 4、未対応 subopcode
     （例 `0x00` v128.load、`0x80` i16x8.abs、relaxed `0x100`）、2 バイト LEB の境界。
2. **SSA 型・op・Verifier・dump**（0.5–1 日）
   - `internal/ssa`: `SType::V128` は既存。`ConstLit` に V128 16 バイト、`OpKind` に
     `V128Const` / `V128Xor` / `I32x4ExtractLane` を追加。型規則は
     `V128 -> V128`、`V128, V128 -> V128`、`V128 -> i32`。
   - `ssa_build.mbt`: strict 経路のホワイトリストに 3 命令を追加。V128 の関数引数・戻り値・
     local は S1 では「未対応なら明示 TranspileError」に留め、S2 で広げる。
   - dump に定数 16 バイトを決定的に出す（hex）。
3. **MoonBit AST / lower / 描画**（1–2 日）
   - `internal/moon_ast` に `MType::V128` と、`@simd` 呼び出しを表す型付きノードを追加
     （文字列 Raw 経路は作らない）。
   - `internal/moon_backend` で 3 命令を lower。`v128.const` は `@simd.i32x4_const`（4×UInt32）で
     ビット保持、`v128.xor` は `@simd.v128_xor`、`i32x4.extract_lane` は
     `@simd.i32x4_extract_lane` + `UInt32 -> Int32` のビット再解釈。
   - 生成パッケージの `moon.pkg` テンプレートに `moonbitlang/core/simd` の import、
     `options("allow-experimental-packages": ["moonbitlang/core/simd"])`、
     `warnings = "-alert_experimental"` を追加（`moon check --deny-warn` を通すため）。
     `constraints.md` §2 の実測を参照。
4. **E2E / 差分**（1 日）
   - 手書き Wasm（または wabt 生成）で 3 命令を実行し、Node `v26.15.0` の `WebAssembly` を
     オラクルに生成コード（native / js / wasm）と比較。期待値は元 Wasm の実行結果から取得。
   - 生成コードの MoonBit ビルドは `moon build --target native --release` と
     `--target wasm` の両方で確認。`moon check --deny-warn` も生成パッケージで確認。
5. **CI / レビュー**（0.5 日）
   - 既存 CI の必須チェックを弱めず、SIMD 専用の e2e step を追加。
   - 独立レビューに base/head SHA、対象 3 命令、負例、実測を渡す。

合計見積り: **3.5–5.5 人日**（S1 の実装・テスト・レビュー準備。CI 実行待ちは含まない）。
S1 の合格条件は「3 命令が decode → SSA strict → 生成パッケージ実行まで通り、
未対応 subopcode / lane 範囲外 / 切り詰めが明示エラーになり、既存回帰が不変」である。

## 6.1 表の独立照合（自己参照でないこと）

`tools/simd_spec/check_table.py` は同梱 TSV の整合（重複・欠落・Markdown 一致）を検査するが、
TSV 自身を公式資料と照合はしない。独立照合として S0 レビューでは次の 2 資料から 236 命令を抽出して
集合比較し、**完全一致**を確認した（レビュー記録 `.local/reviews/simd-s0.md`）:
- `WebAssembly/simd` `BinarySIMD.md`（commit `a78b98a6899c9e91a13095e560767af6e99d98fd`）
- `WebAssembly/spec` tag `wg-2.0` の `interpreter/binary/decode.ml`
また spec tests 58 ファイルは git blob SHA と SHA-256 を公式 tag と照合し 58/58 一致（`spec_test_manifest.tsv`）。

## 6.2 S2（v128 の受け渡しと整数 lane 操作）

- v128 の**引数・戻り値・local（可変含む）・select** を SSA で受け渡せる。v128 global は Phase 7 まで
  両モードで明示 `TranspileError`（黙った型変換をしない）。
- 整数 lane 23 命令: splat 4 / extract 6（i8x16・i16x8 の s/u と i32x4・i64x2）/ replace 4 / bitmask 4 /
  any_true 1 / all_true 4。lane 即値は 1 バイトで、範囲外は decode エラー（panic しない）。
- 生成: `@simd.i8x16_extract_lane_s` 等 + `reinterpret_as_int*`、`@rt.b2i`、`i*_splat`/`replace_lane` の
  ビット再解釈。v128 の local は zero-init `@simd.i32x4_const(0,0,0,0)`。
- 検証: e2e E42（v128 引数→local→xor→戻り、runner が v128 を構築して lane 3 を比較）と
  E43（23 命令のチェックサムを Node engine と比較）。wbtest A42-A47。
- S1 からの仕様変更: `I32x4ExtractLane(lane)` を `V128ExtractLane(shape, lane)` に統一（decode 0x1B は
  shape=I32x4）。v128 local の「未対応」テスト 1 件と B12 の Legacy フォールバック期待を S2 仕様へ更新。

## 6.3 S3（SIMD メモリ 22 命令）

- 0xFD 0x00 / 0x0B + memarg（align/offset u32 LEB）。16B 幅で `Memory::check_v128`（`byte_len - 16`）が境界検査し、
  `@simd.v128_load/store(rt.mem.data, check_v128(...))` を生成。OOB は Legacy と同じ語彙。
- 効果は Phase 7 の Load/Store と同一（`may_trap` + read/write、pos 順序、DCE/簡約対象外）。
- 追加 20 命令: 拡張 load 6（load8x8 / load16x4 / load32x2 の s/u、すべて 8B 読み）、splat 4、zero 2、
  lane load 4 / lane store 4。lane 数は 8→16 / 16→8 / 32→4 / 64→2。
- 幅ごとの `check_bytes(addr, width)` で境界検査（OOB は Legacy と同じ語彙）。lane 系は `OpKind::LoadLane` /
  `StoreLane`（addr と vec の 2 入力、lane 即値）で、`@simd.v128_load*_lane` / `store*_lane` へ lower。
- 検証: e2e E48（16B load/store）と E49（20 命令の拡張/splat/zero/lane、幅ごとの境界、部分 lane store 不変、
  未使用 trap 保持、addr→vec 順）。wbtest A64-A68。Legacy は 22 命令すべて明示エラー。

## 6.4 S4a（v128 論理・bitselect・shuffle/swizzle 7 命令）

- `v128.not` / `v128.and` / `v128.andnot` / `v128.or` / `v128.bitselect`（(a&mask)|(b&~mask)）、
  `i8x16.shuffle`（16 lane 即値 0..31）、`i8x16.swizzle`（index >= 16 は 0）。
- IR は pure（may_trap=false、movable）。DCE で未使用なら削除される。dump/生成は
  `@simd.v128_not` / `v128_and_` / `v128_andnot` / `v128_or_` / `v128_bitselect` / `i8x16_shuffle` / `i8x16_swizzle`。
- 検証: e2e E51（4 cases、順序依存チェックサム）、wbtest A71-A73。Legacy は 7 命令を明示エラー。

## 6.5 S4b（i8x16 整数演算 17 命令）

- `i8x16.abs/neg/popcnt`、`i8x16.shl/shr_s/shr_u`（shift count は core simd library 内で `& 7`）、
  `i8x16.add/add_sat_s/add_sat_u/sub/sub_sat_s/sub_sat_u/min_s/min_u/max_s/max_u/avgr_u`。
- IR は pure（`UnOp::I8x16*`、`BinOp::I8x16*`、`OpKind::V128Shift(ShiftKind, shift, vec, out)`、movable、DCE 可能）。
  生成形は `@simd.i8x16_abs(v)` / `@simd.i8x16_add(a, b)` / `@simd.i8x16_shl(v, s)` 等。
- 検証: e2e E52（6 cases、trap なし、engine 一致）、wbtest A74-A76。Legacy は 17 命令を明示エラー。

## 6.6 S4c（整数比較 36 命令）

- i8x16/i16x8/i32x4 の eq/ne/lt/gt/le/ge の s/u（各 10）、i64x2 の符号付き 6（eq/ne/lt_s/gt_s/le_s/ge_s）。
- IR: `V128CmpKind` 36 値（`name()`=wasm mnemonic 全体）、`OpKind::V128Cmp(kind, a, b, out)`。pure。
  **結果は V128 のマスク**（lane 全ビット 1/0、int 化しない）。dump `v3 = i8x16.lt_s v0, v1 : v128`。
- lower: `@simd.<shape>_<op>(a, b)`（すべて V128 返し）。Legacy は 36 命令を明示エラー。
- 検証: e2e E53（4 cases、s/u 境界、マスク全ビット 1/0、engine 一致）、wbtest A77-A79。

## 6.7 S4d（i16x8 整数演算 18 命令）

- `i16x8.abs/neg`、`i16x8.q15mulr_sat_s`、`i16x8.shl/shr_s/shr_u`、`i16x8.add/add_sat_s/add_sat_u`、
  `i16x8.sub/sub_sat_s/sub_sat_u`、`i16x8.mul`、`i16x8.min_s/min_u/max_s/max_u`、`i16x8.avgr_u`。
- IR: `UnOp::I16x8Abs/Neg`、`BinOp::I16x8*` 13 種、shift は `OpKind::V128Shift(ShiftShape, ShiftKind, shift, vec, out)`。
  `ShiftShape { I8x16; I16x8 }` で形状を明示（i8x16 の既存 dump は不変）。すべて pure（movable、DCE 可能）。
  shift count の `& 15` は core simd library 内で行う。
- lower: `@simd.i16x8_abs/neg/q15mulr_sat_s`、`@simd.i16x8_shl/shr_s/shr_u(v, s)`、二項 13。
  Legacy は 18 命令を明示エラー。
- 検証: e2e E54（8 cases、trap なし、engine 一致）、wbtest A80-A82。inventory 125/236。

## 6.8 S4e（i32x4 / i64x2 整数演算 20 命令）

- i32x4: abs/neg/shl/shr_s/shr_u/add/sub/mul/min_s/min_u/max_s/max_u（12）、
  i64x2: abs/neg/shl/shr_s/shr_u/add/sub/mul（8）。i64x2 に min/max/sat は仕様上ない。
- IR: `UnOp::I32x4Abs/Neg/I64x2Abs/Neg`、`BinOp::I32x4*` 7・`I64x2Add/Sub/Mul`、`ShiftShape` に `I32x4`/`I64x2` を追加。
  すべて pure（movable、DCE 可能）。shift count のマスクは core simd library 内（i32x4 `& 31`、i64x2 `& 63`）。
- lower: `@simd.i32x4_*` / `@simd.i64x2_*`（shift は `(v, s)`、他は `(a, b)`/`(v)`）。Legacy は 20 命令を明示エラー。
- 検証: e2e E55（13 cases、trap なし、engine 一致）、wbtest A83-A85。inventory 145/236。

## 6.9 S4f（narrow / extend / extmul / extadd_pairwise / dot 33 命令）

- narrow 4（i8x16.narrow_i16x8_s/u、i16x8.narrow_i32x4_s/u）、extend 12（i16x8/i32x4/i64x2 の low/high s/u）、
  extmul 12、extadd_pairwise 4、i32x4.dot_i16x8_s 1。
  narrow の `_u` は**入力を符号付きとして 0..max に飽和**する仕様どおり（core simd 実装で確認）。
- IR: `V128NarrowKind`(4) / `V128ExtendKind`(12) / `V128ExtMulKind`(12) / `V128ExtAddKind`(4) と
  `OpKind::V128Narrow/Extend/ExtMul/ExtAddPairwise/Dot`。入出力 V128、pure（movable、DCE 可能）。
- lower: `@simd.<mnemonic の . を _ に置換>`（2 入力 `(a, b)`、1 入力 `(v)`、dot は `(a, b)`）。
  Legacy は 33 命令を明示エラー。
- 検証: e2e E56（11 cases、trap なし、engine 一致）、wbtest A86-A88。inventory 178/236（残り 58 は S5）。

## 6.10 S5a（f32x4 / f64x2 演算・丸め・splat/lane 36 命令）

- splat 2、extract_lane/replace_lane 4（lane 0..3 / 0..1）、arith 22（abs/neg/sqrt/add/sub/mul/div/min/max/pmin/pmax）、
  rounding 8（ceil/floor/trunc/nearest、nearest は ties-to-even）。
- IR: `F32x4Splat/F64x2Splat`、`F32x4ExtractLane/F64x2ExtractLane`、`F32x4ReplaceLane/F64x2ReplaceLane`、
  `F32x4Un/F64x2Un`、`F32x4Bin/F64x2Bin`。純粋（may_trap=false、movable）だが NaN/丸めのため
  R01-R05 の簡約対象外。min/max は NaN 伝播 + ±0 のビット OR/AND、pmin/pmax は第 1 オペランド優先
  （core simd 実装で根拠確認）。
- lower: `@simd.f32x4_splat(x)`、`@simd.f32x4_extract_lane(v, lane)`、
  **`@simd.f32x4_replace_lane(v, x, lane)`**（API は value, replacement, lane の順）、arith/rounding 各 API。
  Legacy は 36 命令を明示エラー。
- 検証: e2e E57（8 cases、NaN は NaN 性で比較・非 NaN はビット一致、engine 一致）、wbtest A89-A91。
  inventory 214/236。

## 6.11 S5b（f32x4 / f64x2 比較・変換 22 命令、236/236 達成）

- 比較 12（f32x4/f64x2 の eq/ne/lt/gt/le/ge、結果は V128 lane マスク、NaN は eq/lt/gt/le/ge 偽・ne 真）、
  demote/promote 2、convert 4（f32x4.convert_i32x4_s/u、f64x2.convert_low_i32x4_s/u）、
  trunc_sat 4（i32x4.trunc_sat_f32x4_s/u、i32x4.trunc_sat_f64x2_s/u_zero、trap なし・NaN→0・飽和・f64x2 系は上位 2 lane 0）。
- IR: `FloatCmpOp`(6)・`V128ConvertKind`(10)、`OpKind::F32x4Cmp/F64x2Cmp/V128Convert`。pure（movable）、
  NaN/丸めのため R01-R05 対象外。
- lower: 比較は `@simd.f32x4_eq` 等、変換は `@simd.f32x4_demote_f64x2_zero` 等 10 種。結果は V128 のまま。
  Legacy は 22 命令を明示エラー。
- 検証: e2e E58（8 cases、216 cases/2052 cells/self-check 928）、wbtest A92-A94。inventory 236/236。
- **既知の toolchain 問題**: MoonBit native `--release` で `@simd.i32x4_trunc_sat_*` に定数 V128 を渡す
  複数呼び出しが誤値を返す（debug/js/wasm/wasm-gc は正しい）。E58 の trunc_sat 2 ケースは入力の実行時値化で回避し、
  最小再現と実測を `.local/toolchain-issues/` に記録（`docs/simd/constraints.md` §7 参照）。

## 7. 未解決事項

1. **Legacy 経路の扱い（Phase 13 で既定変更、Phase 14 で撤去）**: Phase 13 で `transpile` と CLI の既定は
   strict SSA になり（S8 未達はユーザー判断「未達でも良い」で記録したまま既定化）、Phase 14 で
   Legacy 経路・旧文字列 emitter・`SsaMode`・旧 CLI 切替を撤去した。SIMD 命令（`v128.const`/`v128.xor`/
   `i32x4.extract_lane`）を含むモジュールを Legacy で transpile した場合は
   `TranspileError("SIMD requires --ssa=on: ...")` を返す（`--ssa=on` 必須）。
   v128 **型のみ**（命令なし）の既存挙動は変えない（従来どおり `type:v128` フォールバック / strict でエラー）。
   SIMD 命令を含む関数が他理由で SSA 不適格な場合も Legacy フォールバックせず `TranspileError`。
2. **MoonBit ツールチェーンの固定**: CI の `moonbit-community/setup-moonbit` は版を固定していない
   （Windows は `latest`）。V128 / `core/simd` は実験的 API なので、S1 で最低版を固定し、
   `allow-experimental-packages` と `-alert_experimental` の扱いを契約化する必要がある。
3. **V128 定数の IR 表現**: 16 バイト配列 / `(UInt64, UInt64)` / 4×UInt32 のどれにするか。
   CSE・DCE・dump・Lower の等値性に影響する。S1 で決定する。
4. **生成パッケージのメモリ表現**: load/store は `FixedArray[Byte]` 前提の API。S3 で
   既存ランタイムのメモリ表現・境界検査・OOB trap の位置を確認する必要がある。
5. **validation 層の不在**: SIMD spec には `assert_invalid` 669 / `assert_malformed` 510 がある。
   現行 decoder は構文解析のみ（Q16）。S6 の合格範囲を「return/trap から」と明示するか、
   SIMD 用の検証を追加するかを決める。
6. **Relaxed SIMD の明示拒否**: `0xFD 0x100`–`0x113` を「未対応 subopcode」として拒否し、
   LEB128 を途中で切らない負例が必要。
7. **memarg の拡張**: memory64 / multi-memory の memarg は `wg-2.0` の固定幅 SIMD の範囲外。
   既存 `read_memarg` の u32 align/offset を維持し、範囲外を明示エラーにする。
8. **v128.globals / v128 local / 型付き select**: 0xFD 表の外側だが SIMD の完全対応に必要。
   `v128.const` を const expr で使う global 初期化、`select` の v128、関数引数・戻り値・
   local の V128 を S2/S3 で扱う。
9. **NaN の自由度**: `f32x4.min/max/pmin/pmax`、`demote/promote`、`nearest` は NaN の
   ビットパターンが仕様上自由度を持つ。整数 const でビット保持する方針と、差分テストで
   許容する範囲を S5 で定義する。
10. **参照系**: Node `v26.15.0` は SIMD を実行できる（S0 の V128 プローブで確認済み）。
    Wasmtime は未固定。wasm5 の SIMD 対応は未確認で、SIMD のオラクルに使わない。
11. **性能**: MoonBit の native は SSE2 命令（`paddd`/`pxor`/`movdqu` 等）を生成することを
    S0 のプローブで確認した。JS backend は BigInt によるエミュレーションで、SIMD 性能は
    期待できない。wasm backend は `v128`/`v128.const`/`i32x4.add` を実際に生成する。
    S7/S8 で backend 別に測定する（`constraints.md` §3）。

## 8. 一次資料 URL

- [WebAssembly/spec（tag wg-2.0）](https://github.com/WebAssembly/spec/tree/wg-2.0)
- [wg-2.0 の test/core/simd](https://github.com/WebAssembly/spec/tree/wg-2.0/test/core/simd)
- [wg-2.0 の interpreter/binary/decode.ml](https://github.com/WebAssembly/spec/blob/wg-2.0/interpreter/binary/decode.ml)
- [SIMD proposal の BinarySIMD.md（最終 commit）](https://github.com/WebAssembly/simd/blob/a78b98a6899c9e91a13095e560767af6e99d98fd/proposals/simd/BinarySIMD.md)
- [W3C WebAssembly Core Specification 2.0](https://www.w3.org/TR/wasm-core-2/)
- [wabt 1.0.42 release](https://github.com/WebAssembly/wabt/releases/tag/1.0.42)
- [wasm5（既存オラクル、SIMD 対応は未確認）](https://github.com/moonbitlang/wasm5/tree/1be897d99a4f71c0027eb809883bcf6182076dae)
- ローカル一次資料: `~/.moon/lib/core/simd/`（MoonBit `moon 0.1.20261207 (454d7df) / moonc v1.0.0-rc2+ca74ebe6d`）、
  `~/.moon/lib/core/builtin/pkg.generated.mbti`（`V128`）

### 8.1 参照ファイルの SHA-256

| ファイル | SHA-256 |
|---|---|
| `proposals/simd/BinarySIMD.md`（simd repo `a78b98a6899c9e91a13095e560767af6e99d98fd`） | `4893054033ab64fe88d9595f9ff438a1c9ff14b68697a04bb9445e9bf6d73cb0` |
| `interpreter/binary/decode.ml`（spec `wg-2.0`） | `9773379d95e2fe6817ab2362b24023493c3909ec53647c7ce439caf67ccd11a7` |
| wabt 1.0.42 linux-x64 archive | `84895407a6bbb80e918f33b16b2fb2206021c150b6bc9ff6f761263a745ab131` |
| `tools/simd_spec/upstream_simd_opcodes.tsv` | `daa05445aa39e7b19289ed1d19178fdbc076697db83f5b99e0fc80a2c1e29676` |
| `tools/simd_spec/spec_test_manifest.tsv` | `5d729a32d8c8dc262974261d52356912c68f65beb14d1fcb1111ad01b4ad8434` |
