# wasm2moon Structured SSA 移行: Phase 0 基準値（実測）

- 基準 SHA: `3f5622bd1a6480040058c26ae583ce73bea1102c`（origin/main、PR #25 merge 2026-12-14T02:42:44Z）
- 測定日: 2026-12-14 JST
- 測定環境: Linux（x86_64、20 コア）/ moon 0.1.20261207 (454d7df 2026-12-07) / moonc v1.0.0-rc2+ca74ebe6d / node v26.15.0
- 専用 worktree: `.worktrees/ssa`（`feat/structured-ssa`）。共有 checkout には触れていない。
- wasm5 オラクル: 共有 checkout のビルド済みバイナリ（`wasm5_oracle.exe`、sha256 `bc764668c13dfcaad9c14796c7ea84065ccedafc9a27990cc8c8090881fe85cd`、固定 SHA `1be897d9` / v0.1.1）

## 1. テスト基準（すべて exit 0）

| 対象 | コマンド | 実測値 |
|---|---|---|
| 単体（debug） | `moon test --target all` | native 54/54、js 36/36、wasm 36/36、wasm-gc 36/36（Phase 0 開始時の Root 記録。保存ログは無く、release 側で再実測済み） |
| 単体（release） | `moon test --target all --release` | native 54/54、js 36/36、wasm 36/36、wasm-gc 36/36 |
| 評価順・trap 回帰 | `moon run --target native tools/eval_order_regression` | 144/144（16 case × 3 modes × 3 targets） |
| moonc roundtrip smoke（engine + wasm5） | `moon run --target native tools/roundtrip -- --suite smoke --targets js,native,wasm --modes off,prior,recover --oracle engine,wasm5` | 4140/4140 セル、mismatch・build_err・harness_err・unsupported・skip すべて 0、oracle disagreements 0（engine 460 呼出 / wasm5 460 呼出） |
| replay | `--replay smoke/sample_case.json` | 9/9 セル、oracles=2 |
| CLI 負例・故障縮小 | `bash tools/roundtrip/verify_cli_negative_and_shrink.sh <smoke>` | 全 PASS（`PASS negative` 9 行 = 8 ケース + replay を含む、standalone wasm5 460/460、1bit 故障の縮小 15→2 nodes） |
| spec conformance ratchet（js+native） | `moon run tools/spec_runner -- --target both --filter <stable_check と同じ 25 語> ... --baseline tools/spec_runner/core_baseline.json` | 137 modules/各ターゲット（23 skip、114 runnable）、assert_return 6843/6843、assert_trap 606/606、OVERALL 7449/7449、divergence 0、ratchet 0 regressions |
| external data split（js vs native） | `--external-data-threshold 0` | 5 modules、53/53、divergence 0 |

過去参考値（単体 54/54、評価順 144/144、roundtrip 4140/4140）と一致し、新規退行なし。既知の skip は
`core_baseline.json` と同一（137 中 23 modules、spec の skip は return 397 / trap 747 のままで新規追加なし）。
`return_call.wast` は wg-2.0 の `test/core/` に存在しないため 25 語中 24 ファイルを JSON 化（CI の `[ -f ]` ガードと同じ挙動で、環境障害ではない）。

再現手順は `tools/roundtrip` / `tools/spec_runner` の既存 CLI に従う（実測ログは Phase 0 のローカル記録に保持し、本 PR には含めない）。spec 用フィクスチャ（wabt 1.0.42 + WebAssembly spec `wg-2.0` sparse `test/core`）は取得済み。
Phase 0 では期待値改変による検査有効性確認は未実施（§11 の必須項目として Phase 1 以降に実施）。

## 2. 性能基準（Phase 0 実測）

測定規約: [perf.md](perf.md)（6 指標の定義・比較対象・ノイズ対策・判定手順）。Phase 0 の測定 harness はローカル実装（`.local/baseline/perf/`）であり、リポジトリ内への移設は Phase 12 で判断する。
base と current はビルド関連ソースが同一の **control run**（base = current = `3f5622b`、2 回反復）。base/current の比をノイズ床として解釈する。
実行条件: Node v26.15.0 / moon 0.1.20261207 / CPU pin 4 / 静穏時 loadavg 2.2–2.7（loadmax 3.0）/ 15 warmup + 30 measured calls × 3 sets / 順序は Latin-square で回転。
**ノイズ床の実測**: steady 比 ±1.2%（最大偏差 0.9%、run 間差 1.17pt）、startup ±5%、生成ビルド ±6%、サイズ 0%、変換時間は小入力でプロセス床支配のため判定不能。
run をまたぐ絶対時間の比較は不可であり、同一 run 内の比のみを使う。

### 2.1 JS 定常実行（指標 1、wasm ターゲット）

| workload | n | original 中央値 (ms) | base/original | current/original | current/base | 判定 |
|---|---:|---:|---:|---:|---:|---|
| arith | 12,254,902 | 10.694 | 1.0019 | 1.0068 | 1.0049 | PASS |
| branch | 42,683,057 | 11.870 | 0.9466 | 0.9492 | 1.0027 | PASS |
| call | 11,762,215 | 9.960 | 0.9962 | 0.9999 | 1.0036 | PASS |
| memory | 47,202,096 | 9.937 | 0.9927 | 0.9861 | 0.9933 | PASS |

元 Wasm 比 1.05 以下（目標）を満たす。current/base は 0.993〜1.005 でノイズ床内。
2 回目の同一条件 run でも current/original = arith 1.000 / branch 0.954 / call 0.998 / memory 1.003 で 4 負荷すべて PASS（branch は生成コードが約 5% 高速という結果が 2 run で再現）。
変換時間（指標 4）は 64–83 B の小入力では `cmd/main --help` のプロセス床（2.0–5.3 ms）が支配的で、変換時間の優劣はこの入力では判定不能。感度が必要な場合は Phase 1 以降に大きい入力（real suite）で別途測る。
過去参考値（0.988 / 0.997 / 1.002 / 1.088）は流用せず、今回の実測値を基準とする。

### 2.2 起動時間（指標 2、別プロセス）

| case | original (ms) | base (ms) | current (ms) | current/original | current/base |
|---|---:|---:|---:|---:|---:|
| arith | 0.0238 | 0.2643 | 0.2640 | 11.08 | 0.999 |
| branch | 0.0282 | 0.2864 | 0.2830 | 10.04 | 0.988 |
| call | 0.0284 | 0.2856 | 0.2807 | 9.90 | 0.983 |
| memory | 0.0229 | 0.2609 | 0.2620 | 11.44 | 1.004 |

生成モジュールは instantiate 時に `@boot.Module::new()`（Runtime/Host 構築・関数登録・data segment・boot 初期化）を実行するため、
original Wasm 比では約 10 倍になる。`__lazy` variant で分離すると lazy instantiate は 0.034〜0.040 ms（original の 1.2〜1.6 倍）、
初期化コストは 0.23〜0.25 ms で生成 startup の大半を占める。**Phase 1 以降の startup 判定は base/current 比較を主とし、original 比 1.05 目標の対象外**とする。

### 2.3 生成コードサイズ（指標 3）

core4 の各入力で base と current が同一（`.mbt` 40,635〜40,856 B / 11 files / 3 packages / 生成 wasm 3,883〜4,137 B、比 1.0000）。
Phase 1 で SSA 経路の出力が入った後、同条件で比較する。

### 2.4 変換時間・生成パッケージビルド時間・ピークメモリ（指標 4〜6）

control run の current/base は、変換 wall 0.778〜1.087（中央値、プロセス起動込み 3.3〜5.3 ms）、
生成パッケージビルド wall 0.963〜1.057（65〜72 ms）、ピーク RSS は変換 2.27〜2.43 MiB・ビルド 29.0〜29.3 MiB。
いずれも base/current が同一ソースの control run であり、差は harness ノイズとして扱う。絶対値の再現コマンドは [perf.md](perf.md) §5 に固定した。

## 3. 既存の差分検証ツール（変更せず利用する）

- `tools/eval_order_regression`: 16 case × modes（off/prior/recover）× targets（js/native/wasm）
- `tools/roundtrip`: moonc 生成 Wasm の往復検証。engine（Node WebAssembly）と wasm5 の独立 2 オラクル、replay、1bit 故障縮小
- `tools/spec_runner`: WebAssembly core spec の js/native ratchet（`tools/spec_runner/core_baseline.json`）
- `tools/perf_compare/run.mjs`: 4 負荷の簡易比較（原 Wasm / baseline rev / current）

Phase 1 以降、新経路（SSA OFF/ON）は「Legacy と同一の期待値」に対して上記の差分検証へ追加する。
差分検証の期待値・skip・ratchet を緩めない。
