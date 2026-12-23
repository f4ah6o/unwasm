# Phase 20 Conformance & Toolchain レポート（Agent E）

- 基準 BASE: `3a6ad82bd97108cebaa1b2e99df7f8ed7414fb09`（origin/main、PR #102 マージ直後）
- 作業ブランチ: `feat/phase20-e-conformance`（worktree `.worktrees/p20-e`）
- 環境: macOS 26.5.2 (25F84) arm64 / Apple M4 / 16 GiB RAM / moon `0.1.20261126 (ccd306a 2026-11-26)` / moonc `v1.0.0-rc1+3c0520448` / Node `v26.15.1` (V8 `14.6.202.34-node.59`) / Python `3.15.2` / wast2json `1.0.42` / wasm-tools `1.264.0 (992c14cf 2026-12-02)`（macOS aarch64 版を `/tmp` に取得）/ z3-solver `5.5.0.0`（`python3 -m venv` に pip 導入）/ rustc・cargo `1.99.1`。
- 手元 moon は CI pin（`0.1.20261207` / `0.1.20261218`）と異なる。pin 版のローカル再実行は未実施（後述）。
- 実行中は他エージェントの並列ビルドにより load average が 50〜120 程度まで上がっており、長時間テストの実時間は参考値。

## 1. 結果サマリ

| 項目 | 結果 | ローカル実行内容 |
|---|---|---|
| `moon fmt --check` | **PASS** | exit 0 |
| `moon info` | **PASS** | exit 0、追跡ファイルに差分なし |
| `moon check --deny-warn` | **PASS** | exit 0（パッチ適用後も別 target-dir で exit 0） |
| `moon test --target all --release` | **PASS**（初回修正前） | wasm 1,392 / wasm-gc 1,392 / js 1,392 / native 1,439、failed 0 |
| `moon test --target native`（最終修正 `ef10f76` 後） | **PASS** | 1,439 / 1,439、failed 0 |
| `moon prove`（z3 5.5.0.0） | **PASS（ratchet 49）だが 1 timeout** | exit 0、49 goals proved、`internal/lemmas::high_bit'vc` が timeout。CI pin では 5/5 packages・49 goals proved（timeout なし） |
| spec conformance（core、js + native ratchet） | **PASS**（最終修正後も再実行 PASS） | 137 modules / 114 runnable、js・native とも assert_return 6,843/6,843、assert_trap 606/606、OVERALL 7,449/7,449、target diff 0、baseline regression 0（改善 60 件） |
| external data split differential（memory,data） | **未実行** | CI の spec-conformance job で実行。ローカルは core ratchet のみ |
| SIMD official spec（58 `.wast`、native） | **PASS** | 307 modules / 307 runnable、assert_return 24,281/24,281、assert_trap 54/54、OVERALL 24,335/24,335、assert_invalid 669/669 拒否（decode 48 / transpile 621 / fail 0） |
| SSA E2E（`tools/ssa_e2e --oracle engine --self-check`） | **PASS** | cases=308 / fixtures=76、passed=308、failed=0、cells=2,879/2,879、self-check 1,335/1,335 検出 |
| `tools/eval_order_regression --target native` | **PASS** | 48/48 cells（js + native + wasm） |
| roundtrip smoke + dual oracle（engine,wasm5）+ replay + shrink | **PASS** | smoke: 1,380/1,380（js/native/wasm 各 448/448 + handwritten 12 cases）、replay PASS、negative/shrink 全 PASS |
| wasm5 oracle ビルド | **PASS** | `tools/wasm5_oracle/build.sh` で v0.1.1（`1be897d`）を `/tmp` にビルド |
| DuckDB legacy EH fixture（js + native + split ESM） | **PASS（macOS ローカル）** | wasm-tools 1.264.0 で fixture を生成し `check.sh` exit 0。js/native/split すべて V8 と一致 |
| DuckDB SQL integration（Node 24 smoke） | **未実行（ローカル）** | CI `phase18-integration` で実行済み（run 51356002177 success）。`run-sql.sh` は GNU `realpath -m` / `sha256sum` / `timeout` 前提で、本 macOS 環境では未実行 |
| DuckDB base 実モジュールの transpile（release CLI、デフォルト 8MB スタック） | **PASS** | `duckdb-base.wasm` 33,733,211 bytes → 54,897 funcs / 220 chunks / 452 files、exit 0（27m29s、他エージェント負荷下） |
| 1 MB スタック probe（debug / release、`--stack-kb 1024`） | **PASS** | 全制御形状（blocks/loops/tries/ifs/bytes）256 段 PASS、257・1500 段は明示 `TRANSPILE_ERROR`（シグナルなし）。8 MB でも同様 |
| `tools/check_shared_atomics/check.sh` | **PASS（macOS ローカル）** | wasm-tools 1.264.0 を PATH に追加して実行。Wasm / generated JS / mixed worker pairs、owned shared-memory probe（js SharedArrayBuffer + native scalar fallback）が PASS |
| Linux integration（ubuntu CI の check + spec + phase18） | **未実行（macOS では実行不可）** | CI run 51356002177 の ubuntu check / spec conformance / phase18-integration が success |
| macOS | **PASS（ローカル）+ CI** | 本レポートのローカル実行はすべて macOS。CI `check (macos-latest)` も success |
| Windows | **未実行（Windows 環境なし）** | CI `check (windows-latest)` が success（run 51356002177 / 51352831637） |
| CI pin moon `0.1.20261207` / `0.1.20261218` でのローカル再実行 | **未実行（取得不可）** | インストーラで `0.1.20261207` を取得しようとしたが `cli.moonbitlang.com/binaries/0.1.20261207/...` が HTTP 403。`0.1.20261218` も同様に 403。手元は `0.1.20261126` |

凡例: **PASS** = ローカルで成功を確認、**FAIL** = ローカルで失敗を確認、**未実行** = ローカルで実行していない（理由を併記）。

## 2. 実行コマンド

すべて worktree `/Users/fu2hito/src/unwasm/.worktrees/p20-e` で実行した。

```bash
# 基本チェック
moon fmt --check
moon info
moon check --deny-warn
moon test --target all --release

# moon prove（CI と同じ z3-solver 5.5.0.0 を venv に入れる）
python3 -m venv /tmp/p20e-z3env
/tmp/p20e-z3env/bin/pip install -q z3-solver==5.5.0.0
PATH="/tmp/p20e-z3env/bin:$PATH" moon prove

# core spec conformance（CI と同じ wabt 1.0.42 / WebAssembly/spec wg-2.0）
git clone --depth 1 --branch wg-2.0 --filter=blob:none --sparse \
  https://github.com/WebAssembly/spec.git /tmp/p20e-wasm_spec
git -C /tmp/p20e-wasm_spec sparse-checkout set test/core
# 各 wast を wast2json で /tmp/p20e-spec_json/<name>/<name>.json に変換
moon run --target native tools/spec_runner -- \
  --spec-json-dir /tmp/p20e-spec_json --target both \
  --filter "i32,i64,conversions,memory,memory_copy,memory_fill,memory_grow,memory_size,data,block,loop,if,br,br_if,br_table,call,call_indirect,select,local_get,local_set,global,table_copy,table_grow,table_size,return_call" \
  --batch-size 16 --fail-on-target-diff --baseline tools/spec_runner/core_baseline.json

# SIMD official spec（58 wast、native、--check-negative）
moon run --target native tools/spec_runner -- \
  --spec-json-dir /tmp/p20e-simd_json --target native --batch-size 16 --check-negative

# SSA E2E
moon run --target native tools/ssa_e2e -- --oracle engine --self-check

# eval order regression
moon run tools/eval_order_regression --target native

# wasm5 oracle + roundtrip
bash tools/wasm5_oracle/build.sh /tmp/p20e-wasm5-oracle/wasm5_oracle.exe
W2M_WASM5_ORACLE=/tmp/p20e-wasm5-oracle/wasm5_oracle.exe \
  moon run --target native tools/roundtrip -- --suite smoke \
  --targets js,native,wasm --oracle engine,wasm5 --out /tmp/p20e-rt/smoke
moon run --target native tools/roundtrip -- \
  --replay /tmp/p20e-rt/smoke/sample_case.json --out /tmp/p20e-rt/replay
bash tools/roundtrip/verify_cli_negative_and_shrink.sh /tmp/p20e-rt/smoke

# DuckDB legacy EH fixture（wasm-tools 1.264.0 を PATH に）
WASM_TOOLS=/tmp/p20e-wasm-tools/wasm-tools-1.264.0-aarch64-macos/wasm-tools \
  bash tools/duckdb_legacy_eh/check.sh
```

補足:
- `moon run` を複数同時に走らせると `_build/.moon-lock` で待つため、一部は `--target-dir /tmp/...` の別ビルドディレクトリで実行した。結果は同じソースツリーに対するもの。
- core spec の `CORE_SPEC_FILTER` に含まれる `return_call` は wg-2.0 の `test/core` に存在せず、CI と同じくスキップ（存在する 24 `.wast` を実行）。
- SIMD spec fixtures は `/tmp/p20e-wasm_spec/test/core/simd/*.wast`（58 ファイル）を同じ wabt 1.0.42 の `wast2json` で変換した。
- wasm-tools は macOS aarch64 公式リリース `wasm-tools-1.264.0-aarch64-macos.tar.gz` を `/tmp` に展開して使用（リポジトリには同梱しない）。
- wasm5 oracle の `build.sh` は `/tmp` の clone で `moon update` するため、サンドボックスでは `~/.moon/registry` のロック更新が拒否された。`MOON_HOME=/tmp/p20e-moonhome`（`~/.moon/registry` をコピー）を渡してビルドに成功。oracle バイナリは `/tmp/p20e-wasm5-oracle/wasm5_oracle.exe`。

## 3. 詳細結果

### 3.1 `moon test --target all --release`

最終コード（Guard パッチ適用前の `3a6ad82` ツリー）で実行し EXIT 0:

```
Total tests: 1392, passed: 1392, failed: 0. [wasm]
Total tests: 1392, passed: 1392, failed: 0. [wasm-gc]
Total tests: 1392, passed: 1392, failed: 0. [js]
Total tests: 1439, passed: 1439, failed: 0. [native]
```

### 3.2 `moon prove`

- コマンド: `PATH="/tmp/p20e-z3env/bin:$PATH" moon prove`（z3 5.5.0.0）
- 結果: exit 0、`Summary: 4 of 5 packages proved / 49 goals proved, 1 timeout`
  - `internal/div_guard`: 1 goals proved
  - `internal/lemmas`: 11 goals proved, 1 timeout（`high_bit'vc` / `cannot prove postcondition` / `Timeout`）
  - `internal/lemmas/p10`: 7 goals proved
  - `internal/lemmas/p5`: 15 goals proved
  - `internal/lemmas/p9`: 15 goals proved
- CI の ratchet（`>= 49 goals proved` を最終サマリ行で判定）は満たす。ただし **ローカルでは 1 goal が timeout** であり「全 goal 証明」ではない。
- CI run 51356002177 の ubuntu job ログ（moon `0.1.20261218`）では `5 of 5 packages proved` / `49 goals proved` で timeout なし。ローカルとの差は moon 版（`0.1.20261126`）による prover 出力差と考えられ、CI pin で再実行できないため厳密な切り分けは未実施。
- 注意: `moon prove` は timeout があっても exit 0 を返し、CI も最終サマリの proved 数だけを見る。タイムアウトを失敗扱いにする運用改善は本タスクの範囲外（残課題）。

### 3.3 SIMD official spec（native）

- コマンド: `moon run --target native tools/spec_runner -- --spec-json-dir /tmp/p20e-simd_json --target native --batch-size 16 --check-negative`
- 対象: `WebAssembly/spec` wg-2.0 の `test/core/simd/*.wast` 58 ファイルを wast2json 1.0.42 で変換した 307 module blocks。
- 結果: **PASS**（exit 0、Elapsed 435.7s）
  - `Transpile OK: 307/307 (100.0%)`
  - `Compile OK: 307/307 (100.0%)`
  - `assert_return: 24281/24281 (100.0%) [skipped: 0]`
  - `assert_trap: 54/54 (100.0%) [skipped: 0]`
  - `OVERALL EXEC: 24335/24335 (100.0%)`
  - `assert_invalid (ssa=strict): 669/669 (100.0%) [decode-reject=48, transpile-reject=621, fail=0]`
  - `assert_malformed (text): 510 case(s) ignored`（wast2json が .wat を出すため binary malformed のみ対象。README の記載どおり）
- 注: この SIMD spec 実行は **現在の CI には含まれていない**（`.github/workflows/stable_check.yml` の spec-conformance job は core のフィルタのみ）。ローカル実行結果として記録する。`tools/simd_spec/probe_current_state.sh` / `probe_moonbit_simd.sh` は S0 時点の capability probe で、今回の SIMD 実装後の状態確認としては実行していない（残課題）。

### 3.4 SSA E2E

- コマンド: `moon run --target native tools/ssa_e2e -- --oracle engine --self-check`
- 結果: **PASS**（exit 0）
  - `ssa_e2e: cases=308 fixtures=76 passed=308 failed=0 cells=2879/2879`
  - `self_check: 1335/1335 tampered cases detected`（期待値 1 ビット改ざんで比較が必ず不一致になることの自己検査）
  - simplify 内訳: `cases=63`、applied 合計（bce=1, cse=2, dce=7, r01=3, r02=4, r03=7, r04=13, r05=6, addr=4, expr=20, licm=1, range=2, load-fwd=2, constprop=1, store-elim=1）、rejected は理由別に出力（`expr:call=2`, `licm:trap=1` 等）。
- 実行時間は他エージェントの負荷により長時間（ログ上は約 25 分以上）。CI では ubuntu-latest の `Structured SSA e2e (strict + fallback, native)` で実行される。

### 3.5 roundtrip / wasm5 oracle

- wasm5 oracle: `tools/wasm5_oracle/build.sh` が v0.1.1（`1be897d99a4f71c0027eb809883bcf6182076dae`）をビルドし `/tmp/p20e-wasm5-oracle/wasm5_oracle.exe` を生成（`MOON_HOME` を一時ディレクトリにした。理由は §2 補足）。
- roundtrip smoke（`--suite smoke --targets js,native,wasm --oracle engine,wasm5`）: **PASS**（exit 0）
  - `PASS cell mode=ssa target=js: pass=448/448 mismatch=0`
  - `PASS cell mode=ssa target=native: pass=448/448 mismatch=0`
  - `PASS cell mode=ssa target=wasm: pass=448/448 mismatch=0`
  - `Handwritten suite: 12 cases executed across 1 modes x 3 targets`
  - `Roundtrip summary: pass=1380/1380 mismatch=0 build_err=0 harness_err=0 unsupported=0 skipped=0`
- replay: `roundtrip.exe --replay /tmp/p20e-rt/smoke/sample_case.json` が **PASS**（`PASS replay i64_clz_wrap_0: oracles=2 cells=3/3`、exit 0）。
- negative / shrink（`tools/roundtrip/verify_cli_negative_and_shrink.sh /tmp/p20e-rt/smoke`）: **PASS**（exit 0）
  - positive replay、tampered expected 1 bit（`expected_oracle_mismatch`）、malformed JSON、missing wasm、corrupt wasm / SHA mismatch、zero targets がすべて期待どおり rc=1。
  - standalone wasm5: `engine_calls=0 wasm5_calls=460` で PASS。unavailable wasm5 はフォールバックせず rc=1。
  - fault injection shrink: `original_nodes:15 → minimized_nodes:2`（`(((x + ...))) → (x).lnot()`、trials=9）。original/minimized の fault 付き replay は rc=1、fault なし replay は oracles=2・cells=1/1 で PASS。
- 注: ローカルの `verify_cli_negative_and_shrink.sh` は worktree の `_build/native/release/build/tools/roundtrip/roundtrip.exe` を参照するため、別 target-dir でビルドした roundtrip バイナリをこのパスへコピーして実行した（ソースは同一）。

### 3.6 DuckDB legacy EH / shared atomics / SQL

- **DuckDB legacy EH**: macOS ローカルで PASS。`WASM_TOOLS=<wasm-tools 1.264.0> bash tools/duckdb_legacy_eh/check.sh` が exit 0。
  - fixture（412 bytes、types=6 / import_funcs=1 / defined_funcs=11 / exports=9）を `audit/eh` に変換。
  - js / native とも V8 の `42,9007199254740993,42,42,42,42,9` に一致。未捕捉 tag/payload と非 catchable trap も一致。
  - split ESM: 11 chunks / 11 funcs / 11 registrations を生成し、typed/catch-all・rethrow・delegate・tag identity・uncaught・trap が PASS。
  - README は Linux 前提だが、macOS + 公式 wasm-tools でも実行できた（CI は ubuntu-latest）。
- **DuckDB SQL integration**: ローカル未実行。CI `phase18-integration`（run 51356002177、job 158663587472 success）で `tools/duckdb_legacy_eh/run-sql.sh /tmp/duckdb-sql-proof` が実行済み。ローカルは GNU ツール・Node 24 前提・時間の都合で省略。
- **DuckDB base の transpile 試行**: 実際の `duckdb-base.wasm`（33,733,211 bytes、sha256 `76be1121...`）を release CLI（パッチ前 `3a6ad82` ツリー）でデフォルトスタック（`ulimit -s 8176` KB）のまま変換し、**SIGSEGV せず exit 0**。`Decoded: types=521, import_funcs=144, defined_funcs=54897, globals=8092, exports=60224, data_segs=9386`、`Generated 452 files (chunks=220, live_funcs=54897, ssa_funcs=54897)`、`Wrote data.bin (2215716 bytes)`。他エージェントの高負荷下で real 27m29s（user 5m40s、sys 0m23s）。§4.5 参照。
- **shared atomics**: macOS ローカルで PASS（exit 0）。`PATH=<wasm-tools 1.264.0>:$PATH bash tools/check_shared_atomics/check.sh`。
  - fixture（568 bytes、types=13 / defined_funcs=19 / exports=19）を `test/atomics` に変換し、`rt.mem.atomic_store_i32` / `atomic_load_i32` が通常 load/store に置換されないことを grep で確認。
  - split ESM 1 chunk（19 funcs / 19 registrations）を生成し、`Shared atomics PASS: Wasm, generated JS, and mixed worker pairs`。
  - owned shared-memory probe: JS（SharedArrayBuffer + Atomics）PASS、native（single-threaded scalar fallback）PASS。
- **パッチ適用後の追加テスト**: `moon test --target native --target-dir /tmp/p20e-test-patched -p f4ah6o/unwasm` が `Total tests: 376, passed: 376, failed: 0.`（exit 0）。全ターゲット release はパッチ前に実行済み（§8 残課題 5）。

### 3.7 プラットフォーム別

- **macOS（ローカル）**: 本レポートのローカル結果はすべて macOS 26.5.2 arm64。CI の `check (macos-latest)` も run 51356002177 / 51352831637 で success。
- **Linux**: ローカル macOS では Linux 専用の CI job を再現できないため未実行。CI run 51356002177 の `check (ubuntu-latest)`・`spec conformance (js + native ratchet)`・`phase18 integration (shared atomics, legacy EH, DuckDB SQL)` がすべて success。Linux 専用ステップは ubuntu check job の `moon prove`、SSA E2E、SSA CLI exit-code matrix、legacy path audit、eval order regression、roundtrip/dual oracle/replay/shrink。
- **Windows**: Windows 環境がないため未実行。CI `check (windows-latest)` が run 51356002177 / 51352831637 で success（Windows 用 toolchain install、moon check / test は matrix 共通）。
- **publish-native.yml**: PR パス条件（`moon.mod`, `tools/*release*.py` 等）に触れていないため今回の変更では起動しない。参照した内容では linux-x86_64 / linux-aarch64 / darwin-aarch64 / windows-x86_64 のビルドと release smoke、linux-x86_64 での `moon fmt --check`・`moon check --target native --deny-warn`・`moon test --target native`・`moon package --list` を実行する。CI pin は `moon 0.1.20261207` 固定。

## 4. SIGSEGV 調査（`transpile_with_ssa` とネイティブスタック）

### 4.1 過去の経緯（コードから確認できる事実）

- `tools/duckdb_legacy_eh/run-sql.sh` は commit `3a3ec1a`（2026-12-21）で `cmd/main` と `build_split_js` を `--release` にし、`ulimit -s 262144 2>/dev/null || ulimit -s 65536` でスタック上限を増やしている。これは **スタックサイズ変更による回避** であり、再帰の深さに上限がない根本原因は直っていない。
- 別系統として、`transpile_with_ssa` が全 SSA dump をメモリ上の `StringBuilder` に溜める経路では、MoonBit ネイティブの `moonbit_unsafe_val_array_blit` が `len >= 2^30` UTF-16 で int32 オーバーフローして SIGSEGV する問題があり、`MAX_IN_MEMORY_SSA_DUMP_UTF16 = 2^29` のガード（`b689a50` / `373bd70`）で `TranspileError` に変えられている。これは今回の再現とは別原因（本再現は dump 長ではなく入れ子深さで落ちる）。
- `b689a50` で `validate_region`（`internal/moon_backend/lower_analysis.mbt`）は反復化済み。しかしデコーダ・SSA 検証・lower には制御構造を再帰で辿る箇所が残っている。

### 4.2 再現（最小入力と深さ）

`tools/phase20_conformance` を追加し、公開 API `transpile_with_ssa` を合成モジュールに対して呼んだ。入力は妥当な Wasm で、`(func (export "f") (param i32) (result i32)` の本体を `N` 段の `block (result i32)` で包み `local.get 0` を返すだけのもの。`deep-loops`（`loop`）・`deep-tries`（legacy `try`）・`deep-ifs`（`if`）も同様に用意した。

- 同じ形の WAT を `wasm-tools 1.264.0` の `parse` + `validate` で検証済み（N=500/512/600/1500 すべて valid）。
- Node v26.15.1（V8）で実行し、N=513/600/1500 でも `f(7)=7` で受理されることを確認。**V8 は 513 段以上を正当な Wasm として受け付ける**。仕様（core 2.0）に実装依存の制御ネスト上限はなく、V8 の上限は別途高い。
- 修正前の debug ビルド（デフォルト 8 MB スタック、`ulimit -s 8176` KB）:

| 形状 | 深さ N | 結果（修正前 debug、8 MB） |
|---|---:|---|
| deep-blocks | 64 | PASS（dump_len 30,887） |
| deep-blocks | 1,000 | PASS（dump_len 6,102,543） |
| deep-blocks | 1,200 | PASS（dump_len 8,764,143） |
| deep-blocks | **1,500** | **SIGSEGV（rc=139）**。`START` 行のみ出力 |
| deep-blocks | 4,000 / 16,000 | SIGSEGV（rc=139） |
| deep-ifs | 1,000 | PASS（dump_len 12,203,878） |
| deep-ifs | **1,500 以上** | **SIGSEGV（rc=139）** |

- `lldb`（8 MB）: N=1,500 は `internal/moon_backend/lower_codegen.mbt:1102` の `lower_op`（`lower_ops → lower_op → lower_block/lower_if → lower_ops` の再帰）。N=16,000 は `ssa_validate.mbt:191` の `ssa_validate_alignment` で先に落ちる。
- release ビルド（8 MB）はフレームが小さく、N=1,500（26.4s）・2,000（21.3s）・3,000（70.6s）は PASS、N=4,000 は 110s の timeout 内に完了しなかった（クラッシュは未観測。dump 長が N に対し二次的に増えるため時間がかかる）。

#### P1 レビュー指摘: 1 MB スタック（Windows 既定相当）の debug ビルド

独立レビュー R の指摘（`ulimit -s 1024` の debug ネイティブビルドで deep-blocks 200/256/384/512 が SIGSEGV、64/128 は PASS、release は 256〜512 PASS）を再現し、追加調査した。

- **初回修正（`db54a34`、上限 512 のガードのみ）の状態**で `ulimit -s 1024` の debug probe を実行:
  - deep-blocks: 64 / 128 / 160 PASS、**192 / 200 / 224 / 256 / 384 / 512 SIGSEGV（rc=139）**。
  - deep-ifs: 153 PASS、**158 以上 SIGSEGV**（154〜157 は PASS）。
  - deep-blocks-bytes: 153 PASS、**160 以上 SIGSEGV**。
  - したがって **上限 512 のガードだけでは 1 MB debug のクラッシュを防げず、当時の docs の「決してシグナル終了しない」は過剰な主張だった**（本節で訂正）。
- **クラッシュ箇所の切り分け（lldb、`ulimit -s 1024`）**:
  - 直接構築した `WasmModule` の deep-blocks N=200: `internal/moon_backend/lower_codegen.mbt:1102` の `lower_op`（lower の再帰。`lower_ops → lower_op → lower_block → lower_ops`）。
  - 実バイナリの deep-blocks-bytes N=200: `decoder.mbt:275` の `Reader::read_instrs`（デコーダ自体の再帰）。
  - つまり 1 MB debug では **デコーダと lower の両方**が深さ約 158〜192 でスタックを溢れさせる。ガードは `transpile_core` 入口にしかなく、デコーダには上限がなかったため、まずデコーダが落ちる経路もあった。

### 4.3 修正（`db54a34` を置き換える追加コミット、Parent 管理のコンパイラ本体）

P1 を受けて、単なる上限値の引き下げではなく、実測に基づく以下の 3 点を実装した（最終的なコンパイラ差分は `.local/phase20-e/parent-patch.diff` を正とする）。

1. **デコーダの反復化（`decoder.mbt`）**: `Reader::read_instrs` を再帰から明示的な `DecodeFrame` スタックによる反復走査へ書き換えた。`block` / `loop` / `if`（then/else）/ legacy `try`（本体・catch・catch_all・delegate）をフレームとして扱い、従来と同じ終端・エラー文言を返す。デコーダ自身は深さ上限を持たず、任意の深さのバイナリを（メモリが許す限り）スタックを消費せずデコードできる。`read_expr` の呼び出しも `read_instrs(0)` に更新。
2. **lower の構造 op fast path（`internal/moon_backend/lower_codegen.mbt`）**: `lower_ops` が `Block` / `Loop` / `If` / `LegacyTry` を `lower_op`（巨大な match と多くのローカルを持つフレーム）経由で呼ばず、直接 `lower_block` / `lower_loop` / `lower_if` / `lower_legacy_try` へディスパッチするようにした。1 MB debug の crash 閾値は約 160 段 → **全形状 288 段 PASS**（blocks/loops/tries は 304 段、ifs は 320 段で SIGSEGV）へ改善。
3. **上限ガードを 256 に変更し、反復入口検査を維持（`decoder.mbt`, `ssa_validate.mbt`, `emitter_pkg.mbt`）**: `MAX_CONTROL_NESTING_DEPTH = 256`。`transpile_core` の先頭（`build_module_plan` より前）で反復走査 `ssa_validate_control_nesting(m)` を呼び、`TranspileError("invalid wasm: control nesting depth exceeds 256 (function body)")` を返す。`decode` を通るバイナリも decode 自体は反復で成功し、`transpile_with_ssa` 側で同じ明示エラーになる。公開 API・`.mbti` は不変。

修正後の 1 MB debug（`ulimit -s 1024`）実測:

| 形状 | 224 | 240 | 256 | 264 | 272 | 288 | 304 | 320 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| deep-blocks | PASS | PASS | PASS | PASS | PASS | PASS | SIGSEGV | SIGSEGV |
| deep-loops | PASS | PASS | PASS | PASS | PASS | PASS | SIGSEGV | SIGSEGV |
| deep-tries | PASS | PASS | PASS | PASS | PASS | PASS | SIGSEGV | SIGSEGV |
| deep-ifs | PASS | PASS | PASS | PASS | PASS | PASS | PASS | SIGSEGV |

- 上限 256 により 257 段以上は再帰処理に入る前に明示エラーになる。`sigsegv_probe.sh --require-guard --stack-kb 1024` の結果（debug、1 MB）: deep-blocks / deep-loops / deep-tries / deep-ifs / deep-blocks-bytes の **256 段はすべて PASS**、**257 段と 1500 段はすべて `TRANSPILE_ERROR ... control nesting depth exceeds 256 (function body)`（exit 0、シグナルなし）**。deep-adds 2000・chain 600・wide 600 も PASS。V8 は 513 段の wasm を受理し `f(7)=7`。
- release ビルドでも 1 MB スタック（`ulimit -s 1024`）で全制御形状（deep-blocks / deep-loops / deep-tries / deep-ifs / deep-blocks-bytes）を確認し、**256 段はすべて PASS、257 段・1500 段はすべて `TRANSPILE_ERROR ... control nesting depth exceeds 256`（exit 0、シグナルなし）**。8 MB の debug/release でも同結果。
- 再現・回帰手順:

```bash
# 1 MB debug（Windows 既定相当のスタック）
bash tools/phase20_conformance/sigsegv_probe.sh --require-guard --stack-kb 1024
# release でも同様
bash tools/phase20_conformance/sigsegv_probe.sh --require-guard --release --stack-kb 1024
# 個別に
moon run --target native tools/phase20_conformance -- deep-blocks 256
moon run --target native tools/phase20_conformance -- deep-blocks 257
moon run --target native tools/phase20_conformance -- deep-blocks-bytes 257
python3 tools/phase20_conformance/make_deep_wasm.py 513 /tmp/deep513.wasm
node -e 'const fs=require("fs");const m=new WebAssembly.Module(fs.readFileSync("/tmp/deep513.wasm"));console.log(new WebAssembly.Instance(m).exports.f(7))'  # 7
```

### 4.4 256 の根拠・限界（重要）

- **1 MB debug での安全余裕**: 修正後の実測で全制御形状が 288 段まで完走し、blocks/loops/tries は 304 段、ifs は 320 段で SIGSEGV する。256 は crash 閾値の約 84%（288 に対して約 12% の余裕）であり、DuckDB base の最大深さ **153 段**（§4.5）を拒否せず、153 に対して約 67% の余裕を持つ。128 では DuckDB base を拒否するため不採用。上限 256 は「DuckDB を通しつつ 1 MB debug の実測 crash 域（≥304）に到達させない」値として選んだ。
- **ガードだけで P1 を解消したのではない**: デコーダを反復化し、lower の再帰フレームを削減したことで、1 MB debug の crash 閾値を約 160 段から約 300 段へ上げた。その上で 256 の入口ガードが 257 段以上を確実に止める。初回修正（512 ガードのみ）は閾値 160 を超える入力を通していたため P1 が残っていた。
- **仕様上妥当な深さを誤って拒否する**: 仕様に上限はなく、V8 は 513 段・1500 段も受理する。257 段以上は **正当な Wasm だが unwasm の実装上限として明示エラー** になる。完全な仕様適合ではない。恒久的には decoder に続き `ssa_validate_alignment` / `ssa_validate_local_indices` / `ssa_validate_eh`、`collect_instr_refs` / `collect_table_mutations` / `has_legacy_eh_instrs`、`ssa_build_instrs`、`region_*`、lower の `lower_block` / `lower_loop` / `lower_if` / `lower_legacy_try` の再帰も反復化し、上限を撤去するのが本命。
- **「決してシグナル終了しない」とは言わない**: 今回の保証は、検証した macOS arm64 の debug/release ビルド・1 MB/8 MB スタック・制御ネスト形状において、深さ ≤256 が完走し、>256 が再帰に入る前に明示エラーになることまで。Windows 実機（MSVC 既定スタック）や CI pin の moon、他形状（極端に大きな式・別の再帰パス）でのスタック安全性は未検証であり、別の再帰経路が原因の SIGSEGV をゼロにすることは主張しない。上限 256 は Windows 既定 1 MB を macOS の `ulimit -s 1024` で模擬した実測に基づく。
- **run-sql.sh の `ulimit -s`**: 今回変更していない（Parent 管理・CI 動作維持）。上限 256 と lower fast path により DuckDB base（深さ 153）のスタック消費は抑えられるが、実機 Windows/CI での再確認が必要。

### 4.5 DuckDB base の実測と実モジュールでの挙動

- **最大制御ネスト深さ = 153 段**。計測方法: `wasm-tools 1.264.0 print duckdb-base.wasm` のテキスト出力をトークン走査し、`block`/`loop`/`if`/`try` で深さ +1、`end`/`delegate` で −1、`else`/`catch`/`catch_all` は不変として最大値を求めた（`max_depth 153 at_line 11571113 final_depth 0`）。同じスクリプトで 512 段 fixture → 512、513 段 fixture → 513 を返すことを確認済み。なお `wasm-tools print` は 100 桁を超えるインデントを打ち切るため、インデント幅からは深さを測れない（最初の計測で 49 と誤ったため方式を変更した）。
- **実モジュール変換（修正前の `3a6ad82` ツリーの release CLI）**: `ulimit -s 8176` KB のまま DuckDB base 33,733,211 bytes を変換して exit 0。54,897 functions / 220 chunks / 452 files / 2.2 GiB の生成物。SIGSEGV は発生しなかった。real 27m29s（user 5m40s、sys 0m23s）は他エージェントの高負荷による待ち時間を含む。
- したがって、**DuckDB base を入力とする過去の SIGSEGV は修正前の release CLI では再現しない**（`b689a50` の `validate_region` 反復化や `run-sql.sh` の release 化・スタック増の組み合わせで回避されている）。一方、合成した 160 段以上では 1 MB debug で再帰がスタックを溢れさせていた（§4.2）。
- **最終修正（反復デコーダ + lower fast path + 上限 256）での DuckDB base 全変換は時間の都合で未再実行**。DuckDB base の最大深さ 153 は 256 未満であり、同等形状の deep-blocks/deep-loops/deep-tries/deep-ifs は 1 MB debug で 256 段まで PASS している。統合 CI（release、Linux/macOS/Windows）での再実行を必須とする。
- DuckDB SQL smoke 本体（Node 24 で SQL を実行する工程）はローカルでは実行していない。CI `phase18-integration` の success を根拠とする。

## 5. #102 で未実行だった項目と現在の CI 実行範囲

`docs/ssa/phase19-selection.md` §5 の「未実行」と、PR #102 本文の「未実行・残課題」に対する現在の状態:

| #102 で未実行だった項目 | 現在の CI での扱い | 根拠（`stable_check.yml`） |
|---|---|---|
| `moon prove`（z3 なし） | **CI で実行済み（Linux）** | `check (ubuntu-latest)` の `Prove optimization guards`。z3-solver 5.5.0.0 を pip し `moon prove`、49 goals ratchet。run 51356002177 の ubuntu ログで 5/5 packages・49 goals proved を確認 |
| spec conformance（core） | **CI で実行済み** | `spec-conformance` job（ubuntu、wabt 1.0.42、spec wg-2.0、`tools/spec_runner` js+native、baseline ratchet） |
| SIMD official spec / SIMD probe（`tools/simd_spec`） | **CI では未実行のまま** | `stable_check.yml` / `publish-native.yml` に `simd_spec`・SIMD spec fixture を走らせる step はない。今回のローカル結果は §3.3 |
| SSA E2E | **CI で実行済み（Linux）** | `check (ubuntu-latest)` の `Structured SSA e2e (strict + fallback, native)`（`tools/ssa_e2e -- --oracle engine --self-check`） |
| roundtrip / wasm5 oracle / replay / shrink | **CI で実行済み（Linux）** | `check (ubuntu-latest)` の `moonc roundtrip smoke + dual oracle (engine,wasm5) + replay + shrink`。`tools/wasm5_oracle/build.sh` で wasm5 をビルド |
| eval order regression | **CI で実行済み（Linux）** | `check (ubuntu-latest)` の `eval order & trap regression` |
| DuckDB legacy EH fixture | **CI で実行済み（Linux）** | `phase18-integration` の `Legacy EH fixture (V8 oracle differential, js + native + split ESM)` |
| DuckDB SQL integration | **CI で実行済み（Linux）** | `phase18-integration` の `DuckDB-Wasm base SQL integration smoke test (Node 24)` |
| shared atomics | **CI で実行済み（Linux）** | `phase18-integration` の `Shared memory atomics, concurrent grow race & external cap regression` |
| Linux integration | **CI で実行済み** | ubuntu check / spec-conformance / phase18-integration の 3 job |
| macOS | **CI で実行済み** | `check (macos-latest)`。run 51356002177 success |
| Windows | **CI で実行済み** | `check (windows-latest)`。run 51356002177 success |
| CI pin moon での再実行 | **CI 自体が pin で実行** | `Verify MoonBit toolchain version` が `0.1.20261207` または `0.1.20261218` を要求。publish-native は `0.1.20261207` 固定。run 51356002177 の ubuntu は `0.1.20261218 (6ec65ea 2026-12-18)` |
| `moon test --target all --release` | **CI で実行済み（3 OS）** | `check` matrix の `moon test --target all --release` |

- CI 実行済みの確認: main の run **51356002177**（head `3a6ad82bd971`、全 5 job success: phase18 integration / check ubuntu / check windows / check macos / spec conformance）と、PR #102 の run **51352831637**（head `47c9a92780ee`、全 5 job success）。URL は §6。
- ローカル未実行は「macOS で再現できない Linux 専用 job」「Windows 環境」「pin 版 moon の取得不可」に限定され、それらは CI で実行済みであることを run の conclusion とログで確認した。SIMD official spec と `tools/simd_spec` probe は CI にもローカルにも未実行（前者は本レポートでローカル実行を試行）。
- `publish-native.yml` の `prepare`（`python3 -B -m unittest discover -s tools -p 'test_release.py' -v`）と 4 プラットフォームの release build / smoke は今回の変更パスに該当せず起動しない。未実行。

## 6. CI URL

- main run 51356002177: https://github.com/f4ah6o/unwasm/actions/runs/51356002177 （success、head `3a6ad82bd97108cebaa1b2e99df7f8ed7414fb09`）
- PR #102 run 51352831637: https://github.com/f4ah6o/unwasm/actions/runs/51352831637 （success、head `47c9a92780ee0d167d52af967442ee74a7282d5b`）
- このブランチの CI run は push 前のため未作成（push/PR は Parent が行う）。

## 7. 変更ファイル・コミット・Parent へのパッチ

- `db54a34` `fix(ssa): reject excessive control nesting before native recursion overflows`（初回修正。上限 512 のガード。P1 指摘を受け `ef10f76` で置き換え）
  - `decoder.mbt`（`MAX_CONTROL_NESTING_DEPTH`、`read_instrs` の depth 引数）
  - `ssa_validate.mbt`（反復走査の `ssa_validate_control_nesting`）
  - `emitter_pkg.mbt`（`transpile_core` 入口で検査）
- `ef10f76` `fix(ssa): iterative decoder, lower fast path and 256 nesting limit for 1MB stacks`（**最終のコンパイラ修正**）
  - `decoder.mbt`: `Reader::read_instrs` を明示的 `DecodeFrame` スタックの反復実装へ。`MAX_CONTROL_NESTING_DEPTH = 256`。
  - `internal/moon_backend/lower_codegen.mbt`: `lower_ops` から構造 op を直接 `lower_block` / `lower_loop` / `lower_if` / `lower_legacy_try` へディスパッチする fast path。
  - `ssa_validate.mbt` / `emitter_pkg.mbt` の入口検査は `db54a34` のまま（上限値は `decoder.mbt` の定数を参照）。
  - **Parent へのパッチ**: `.local/phase20-e/parent-patch.diff`（`git diff 3a6ad82..HEAD -- decoder.mbt emitter_pkg.mbt ssa_validate.mbt internal/moon_backend/lower_codegen.mbt`、`db54a34` + `ef10f76` の累積）。Parent が取り込む場合は `db54a34` と `ef10f76` を cherry-pick するか累積パッチを適用する。コンパイラ変更だけを PR #105 から分離する場合は、この 2 コミット（と対応テスト）を別 PR にできる。取り込まない場合、`sigsegv_probe.sh --require-guard` は失敗する（再現スクリプトとしてはそのまま使える）。
- `f95b6bd` / `9396d48` / `0bf8ff5`（テストツール更新。`deep-loops`・`deep-tries`・`--stack-kb`・256/257 期待値）
  - `tools/phase20_conformance/main.mbt`（`deep-blocks` / `deep-loops` / `deep-tries` / `deep-ifs` / `deep-adds` / `chain` / `wide` / `deep-blocks-bytes`）
  - `tools/phase20_conformance/make_deep_wasm.py`（深い wasm の生成。V8 検証用）
  - `tools/phase20_conformance/sigsegv_probe.sh`（`--stack-kb N` で 1 MB スタック回帰、`--require-guard` で 256 PASS / 257・1500 明示エラーを検証）
- `9a0f246` と本 P1 対応の docs commit（`docs/ssa/phase20-conformance.md`）
- CI workflow の変更は不要（既存 CI を弱めていない）。SIMD official spec / `tools/simd_spec` を CI に追加する場合は Parent が workflow を管理する。

## 8. 残課題

1. **SIGSEGV の恒久修正（P1 の残り）**: 最終修正で 1 MB debug の閾値は約 160 → 約 300 段に上がり、上限 256 で 257 段以上を明示エラーにできる。ただし 257 段以上の正当な Wasm は拒否する実装制限であり、`ssa_validate_alignment` / `ssa_validate_local_indices` / `ssa_validate_eh`、`collect_instr_refs` / `collect_table_mutations` / `has_legacy_eh_instrs`、`ssa_build_instrs`、`region_*`、lower の `lower_block` / `lower_loop` / `lower_if` / `lower_legacy_try` の再帰は残っている。恒久的にはこれらも反復化して上限を撤去する。
2. **Windows 実機・CI pin での確認**: 1 MB スタックは macOS の `ulimit -s 1024` による模擬。Windows 実機（MSVC 既定スタック）・CI pin moon `0.1.20261207` / `0.1.20261218` で `sigsegv_probe.sh --require-guard --stack-kb 1024` 相当と、最終修正での DuckDB base 全変換を CI で再実行する必要がある（ローカルでは最終修正後の DuckDB base 全変換は未再実行）。
3. `run-sql.sh` の `ulimit -s` 回避は残っている。上限 256 と lower fast path 導入後に不要か、またはどの程度の余裕のためか CI で検証して整理する（Parent 管理）。
4. `moon prove` はローカルで `high_bit'vc` が timeout した。timeout を非ゼロ扱いにするかは運用判断。CI pin での再確認。
5. SIMD official spec（58 wast）の結果と、`tools/simd_spec` probe（`probe_current_state.sh` / `probe_moonbit_simd.sh`）は CI 未実行。§3.3 の結果を参照し、CI 追加要否を判断。
6. 最終修正後は `moon check --deny-warn`・`moon test --target native`（1,439/1,439）・core spec conformance（7,449/7,449）・1 MB debug/release probe をローカルで再確認済み。`moon test --target all --release` は初回修正前の結果のみで、全ターゲット release は統合 CI で確認する。
7. DuckDB SQL integration と Linux/Windows はローカル未実行（CI で実行済み）。ローカル pin 版 moon は配布 URL 403 のため再実行できず。
