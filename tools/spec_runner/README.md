# spec_runner

WebAssembly core spec の `wast2json` 出力（`<name>/<name>.json` と `.wasm`）を
`wasm2moon` で変換し、生成した MoonBit パッケージを `moon test` で実行して
`assert_return` / `assert_trap` を検証するランナー。

## 実行例

既存の core spec ratchet（既定は Legacy、`--ssa off`）:

```bash
moon run tools/spec_runner -- \
  --spec-json-dir /tmp/spec_json \
  --target both \
  --filter i32,i64,conversions,memory,data,block,loop,if,br,br_if,br_table,call,call_indirect,select,local_get,local_set,global,table_copy,table_grow,table_size,return_call \
  --batch-size 16 \
  --fail-on-target-diff \
  --baseline tools/spec_runner/core_baseline.json
```

SIMD spec（58 ファイル）は Structured SSA 経路で実行する:

```bash
export PATH="$HOME/.moon/bin:$PATH"
moon run --target native tools/spec_runner -- \
  --spec-json-dir /path/to/spec_json \
  --ssa on \
  --target native \
  --batch-size 16 \
  --check-negative
```

`--target js` / `--target both` で JS バックエンドも比較できる。
`--ssa strict` は SSA 非対応関数の Legacy フォールバックを禁止する
（SIMD 関数は `on` でもフォールバックしない）。

### unsupported テストの扱い（native の expected-panic）

moon `0.1.20261207` の `moon test --target native` は、名前が `panic ` で始まる
expected-panic テスト（spec_runner が `assert_trap` 用に生成する
`test "panic trap__<mod>__..."`）を実行せず `unsupported` として報告する。
spec_runner は `Total tests: T, passed: P, failed: F, unsupported: U` の `U` を読み、
unsupported を合格に数えない（バッチ内の trap テストから優先的に差し引く）。
そのため native の `assert_trap` は実行できた件数だけが `trap_pass` になり、
`core_baseline.json` の native 側は `trap_pass: 0` と `trap_active: 606`（対象件数）の
両方を記録する。ratchet は `trap_pass` を比較するだけなので、native の未実行件数は
`trap_pass < trap_active` を運用者が確認して判断する（`--ssa strict` の自動ゲートも
未実行を検出しない）。実際の trap 検証は wasm / wasm-gc / js ターゲット、または
native の独立 executable を子プロセス実行する `tools/ssa_e2e` で行う。

## 主なオプション

| オプション | 説明 |
|---|---|
| `--ssa off\|on\|strict` | 変換経路。既定 `off` は従来の Legacy（既存 CI 不変）。`on` / `strict` は `transpile_with_ssa` と `SsaOptions{mode: SsaOn, strict: mode == "strict", simplify: []}` を使う。`prepare_module`・`materialize_batch`・`--check-negative` のすべてで同じ設定を使う。 |
| `--check-negative` | `assert_invalid`（binary）と `assert_malformed`（binary）のモジュールを `decode` → `transpile_with_ssa` で検査し、`decode` 拒否 / `transpile` 拒否 / 受理（fail）を集計する。 |
| `--negative-details` | `--check-negative` の各対象について、区分（decode-reject / transpile-reject / accepted）・wast の行番号・`text` の期待文言・拒否時のエラー文言を 1 行ずつ出力する。既定出力は変更しない。 |
| `--target js\|native\|both` | 生成テストの実行バックエンド。 |
| `--filter a,b` | `.wast` 名（拡張子なし）で絞り込む。 |
| `--batch-size N` | 1 つの `moon test` 実行にまとめる module 数。 |
| `--fail-on-target-diff` | `--target both` で js/native の `compile_ok` / `ret_pass` が異なれば exit 1。実行環境差のある `trap_pass` は比較対象外なので、trap は baseline の `trap_pass` / `trap_active` を確認する。 |
| `--baseline FILE` / `--write-baseline FILE` | 既存 core spec のラチェット用。 |

## v128 の扱い

### 引数（`fmt_arg`）

JSON の `{"type":"v128","lane_type":"i8|i16|i32|i64|f32|f64","value":[...]}` を
`@simd.i32x4_const(w0, w1, w2, w3)` に変換する。16 バイトをリトルエンディアンの
4 個の `UInt32` ワードへビット保持でパックする（f32/f64 はビットパターン）。
各ワードは `0x` + 8 桁 16 進 + `U`（例: `0xffffffffU`）。

### 期待値（`fmt_check`）

整数 lane 抽出（i8x16/i16x8/i32x4/i64x2）で全 lane の生ビットを取り出し、1 lane でも不一致なら失敗する。
f32/f64 lane も Float へ取り出さず **i32x4/i64x2 の整数 lane として**比較する（JS target で Float 取り出しが
signaling NaN を quiet 化するのを避けるため）。

- 整数 lane（i8/i16/i32/i64）: 符号なし抽出値とのビット一致
  （i8/i16/i32 は `UInt32`、i64 は `UInt64`）。
- f32/f64 lane: 通常値はビット一致（整数 lane 抽出値と `0x7FC00000` 等のマスクで比較）。
- `nan:canonical`: 符号を除いたビット列が canonical NaN
  （f32: `0x7FC00000`、f64: `0x7FF8000000000000`）と一致。
- `nan:arithmetic`: quiet NaN（f32: `(bits & 0x7FC00000) == 0x7FC00000`、
  f64: `(bits & 0x7FF8000000000000) == 0x7FF8000000000000`）。

全 lane の比較を `&&` で 1 式にまとめる。未知の lane_type・lane 数不一致・
不正な pattern は `None` を返し、skip として集計する（合格扱いにしない）。

### 多値結果と skip

複数結果のうち 1 つでも v128 を含む `assert_return` は、多値戻り値の v128 未対応
（Phase 7）のため `multivalue-v128` として skip し、`ret_total - ret_skip` の
実行対象から外す。skip 理由は summary の `assert_return skip reasons:` に件数付きで
表示する。ほかの skip 理由は `arg-v128-unsupported` / `arg-unsupported` /
`expected-v128-unsupported` / `expected-unsupported` / `export-missing` /
`action-module` / `module-skipped:imports/linking`。

### 生成テストパッケージの `@simd` 設定

`spec_test.mbt` が `@simd.` を含むときだけ、生成した `boot/moon.pkg` に
`"moonbitlang/core/simd" @simd` と
`options("allow-experimental-packages": ["moonbitlang/core/simd"])`、
警告抑制（chunk と同じ `warnings` に test 専用 import の未使用警告 `-29` を追加）を
入れる。`@simd` を使わない既存の非 SIMD 生成パッケージはバイト単位で従来と同一。

## `--check-negative` の範囲

- 対象は `assert_invalid`（binary）と `assert_malformed`（binary）。
  どちらも `decode` を先に試し、成功したものだけ `transpile_with_ssa` する。
  `decode` 拒否と `transpile` 拒否を分けて集計する（Legacy の SIMD 拒否による
  誤った pass を避けるため、`--ssa` と同じ設定を使う）。ただし未実装機能による
  TranspileError も「拒否」に数えられるため、`--ssa on` での実測では
  拒否理由が `invalid wasm:`（検証層）であることを `--negative-details` で
  確認してから数字を読む。Phase 7-validation 以降、SIMD spec 58 ファイルの
  `--ssa on` 実測は 669/669 拒否:
  `decode-reject=48, transpile-reject=621, fail=0`
  （48 = invalid lane index の decode 拒否。621 = 600 type mismatch + 20 alignment +
  1 unknown local。extra stack の `simd_load.19` は type mismatch 600 に含まれる）。
  `--ssa on` は `SsaOptions{mode: SsaOn, strict: false}`、`--ssa strict` は
  `strict: true` で、どちらも同じ検証層（全定義関数の alignment スキャン →
  適格関数の SSA 構築検証、DCE 前）を通る。不適格関数は `strict` なら
  `strict SSA:`、非 strict なら local 索引スキャン（unknown local）を行う。
  alignment 超過は適格性に関係なく `invalid wasm: alignment ...` で拒否される
  （strict でも alignment エラーが先に出る）。`--ssa strict` の負例実測も
  `669/669 [decode-reject=48, transpile-reject=621, fail=0]`。
- `--ssa off`（Legacy）は検証層の対象外（Phase 14 撤去予定）。`transpile_with_ssa` を
  `mode: Legacy` で呼ぶ既存挙動のままなので、decode で落ちない invalid モジュールは
  `decode-reject=48 / transpile-reject=0 / fail=621` として受理される。Legacy の
  検証が必要な場合は `--ssa on` または `--ssa strict` で実行する。
- `assert_malformed` の `module_type: "text"` は `wast2json` が `.wat` を残すだけで
  バイナリを生成しないため対象外。件数を `assert_malformed (text): N case(s) ignored`
  として表示する（SIMD spec の malformed 510 件はすべて text）。
- `--negative-details` は負例ごとに
  `[transpile-reject] simd_align/simd_align.44.wasm (L54, expected "..."): invalid wasm: ...`
  の形式で出力し、`accepted` の場合はエラー文言を付けない。残件の分類（wabt の
  `text` と wasm-objdump による確認）に使う。

## 制限

- 複数結果の v128 は skip（未検証）で、合格には数えない。
- 定義 v128 global は SSA（Phase 7-global）で対応済み。imported global は未対応（`global-import` 不適格）のため、
  対象モジュールは Legacy フォールバックまたは明示エラーになる。連鎖（linking）モジュールは
  `--filter` の対象に含めても task 0 で実行されない。
- 生成テストは `boot/spec_test.mbt` を `moon test` で実行する。`moon check --deny-warn`
  を生成パッケージへ直接実行すると、既存のテストコード由来の
  `test_unqualified_package` 警告が出る（ランナーは `moon test` を使う）。
