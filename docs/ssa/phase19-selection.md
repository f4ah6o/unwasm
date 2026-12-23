# Phase 19 選択統合レポート（DeepSeek 1214）

- 基準 BASE: `ccbb76a7b38c40f84b6712af8e9c19e3465bbab1`（origin/main、作業開始時と同一）
- 参照 PR #98: `f5d1850c0938d4005473718695c385cc68f31045`、merge-base `8051942f30d01eff6fb7dffeea76d9f3020130cd`（参照取得のみ。一括 merge / cherry-pick / 上書きなし）
- 最終コード SHA: `8d0ca4929a0fc6c86a20563f1bfea964d819008e`（最終ブランチ `feat/phase19-selection` は本文書を含む 4 コミット。作業履歴ブランチ `feat/phase19-r2-integration` HEAD `1988a84` とツリー同一）
- 性能測定は CLI 出力が同一の `72ee3539721445864c05458e4cb590f51b55f8cb` で実施。`8d0ca49` は公開 API `SsaOptions::default()` の BASE 互換 loop 既定、CLI help/コメント、テスト期待値、本文書の更新のみ（CLI 生成物は不変。R が K1 で API 既定 = BASE IDENTICAL を実測）
- 環境: macOS 26.5 arm64 / Apple M4 / Node `v26.15.1` (V8 `14.6.202.34-node.59`) / moon `0.1.20261126 (ccd306a)`。CI の pin は `0.1.20261207` または `0.1.20261218` で、手元は異なるため pin 版での再実行は未実施。
- 元の作業ツリー（main）と既存の `.worktrees/agent-*` / `step*` / `integration` は変更していない。

## 1. 新しく改善した動作

### 1.1 i64 Demanded Bits（`demand-i64`、opt-in）

`i32.wrap_i64` が観測する下位 32bit だけを必要とする i64 の `add/sub/mul/and/or/xor`・定数 `shl`・`extend_i32_s/u`・`const` を、SSA を変えずに lower 時の Int 式へ狭める計画を追加した。全 use の需要を 2bit マスクの和集合として逆伝播し、分岐合流・ループ境界は full、不明 use・上位観測・右シフト・比較・除算・剰余・call・store 等は full に戻す。trap 演算は元の i64 文として残し、副作用・評価順序を保存する。

既定は OFF（`--ssa-simplify=all,demand-i64` で有効）。`all` や無指定の既定には含まれない。

専用カーネル `hash_mix(20,000,000)`（i64 の mul/xor/add を毎回 `i32.wrap_i64` する合成カーネル、`--ssa-simplify=all` のループ最適化 OFF 同士で比較）を最終 HEAD で再計測:

| 指標 | demand-i64 OFF | demand-i64 ON | ON/OFF |
|---|---:|---:|---:|
| JS 実行時間 中央値（warmup 15 + 30 samples × 3 sets、プロセス起動込み、交互順序） | 186.302 ms | 30.464 ms | **0.164x（約 6.1 倍高速）** |
| p25 / p75 | 184.313 / 188.586 ms | 29.771 / 31.544 ms | — |
| セット別中央値比 | — | — | 0.1638 / 0.1647 / 0.1619 |
| 生成 `runner.js` バイト | 8,475 | 8,452 | -0.3% |
| `runner.js` 内 `BigInt` トークン / `BigInt.asUintN(` / `Math.imul(` | 6 / 4 / 1 | 0 / 0 / 2 | BigInt 演算消滅 |
| 生成 `chunk_000/funcs.mbt` バイト | 508 | 637 | +25.4%（小カーネルのため参照値） |

出力値は両者 `-1387073920` で一致。既存の core4 / K1〜K4 では適用 0・生成物同一（`no_effect`）で、効果は i64 下位需要があるコードに限定される。実アプリでの効果は未確認のため opt-in に留める。

### 1.2 SIMD の既存誤変換修正（#100 の補強）

#98 の lane 解析から #100 に追加できる use は **0 件**（#98 の対象は #100 が既に同等以上に被覆）だったため、追加実装は見送り、重複を固定する回帰テストのみ追加した。検証中に BASE の #100 に次の既存不具合を発見し、修正と回帰テストを採用した:

- `F64x2Cmp`: RepPacked の word mask を f64 lane mask へ二重変換していた → 直接 `demand_word_input(a, out_mask)` に渡す。
- `V128Bitselect`: f64x2 出力の lane mask を語マスクとして扱っていた → rep-space mask を 4-word mask へ拡張してから渡す。
- `ReplaceLane`（32bit→f64x2 保持値 / vec が f32x4）: 上書き word の除外マスクが誤っていた → `out_words` へ拡張し上書き word を除いて `vec_rep` に戻す。
- `simd_zero_lit`: 非需要の Float lane を untyped `0.0`（Double 推論）で出し cross-rep 消費で型エラーになっていた → `Float::reinterpret_from_int(0)` / `(0L).reinterpret_as_double()`。

修正を逆適用すると新規回帰テストが失敗し、修正後に PASS することを R が実測。V8 期待値と生成コードの比較で `fcmp_lane1` 等の不一致が解消した。

### 1.3 ループ境界検査・展開の分離（#99）

`internal/moon_backend/loop_unroll.mbt` に `LoopOptPlan { guarded, factor }` を導入し、`simd_opt.mbt` 側の旧 versioning を削除して単一入口 `transform_counted_loops_with_stats` に統合した。二重変換を禁止し、guard の有無と倍率（One/Two/Four/Adaptive）を独立に選択できる。実適用件数を lower → `ssa_simplify_applied` の `loop-guard` / `loop-unroll2` / `loop-unroll4` / `loop-unroll-adaptive` として CLI に出力する。

**既定は BASE と同じ「guard 付き適応アンロール」を維持した。** 既定 OFF を候補として実測したが、同梱 core4 + K1〜K4 の JS で K1 4.80x / K2 1.78x / K3 2.11x / K4 2.68x と大きな退行になったため不採用。固定 2x/4x・guard のみは opt-in の実験機能として残し、明示 `all` と `PassConfig::all` には混入しない。無指定の CLI 既定と公開 API `SsaOptions::default()`（`transpile()` 経由）は BASE 互換の legacy 15 + `loop-guard,loop-unroll-adaptive` を含む。`loop-unroll2` と `loop-unroll4` の同時指定は明示エラー。

## 2. 個別の採否と根拠

| 担当 | 内容 | 採否 | 根拠 |
|---|---|---|---|
| A | `tools/phase19` 設定別ハーネス、`tools/perf_compare` の統計・生成物差分・`--extra`/`--label` | **採用** | 適用数・拒否理由・実変化関数・生成物/最終成果物ハッシュ・checksum を機械可読記録。適用 0 / no_effect / unsupported / 古いレポート / checksum 不一致を改善扱いしない。node テスト 12/12 PASS |
| B | `demand-i64`（i64 demanded bits） | **一部採用（opt-in のみ）** | 専用カーネルで 6.1 倍、BigInt 演算消滅、R の V8 差分 19,539 チェック不一致 0。core4/K1〜K4 では no_effect、実アプリ未確認のため既定 OFF |
| C | guard/unroll 分離・単一入口・統計、既定 OFF の検討 | **分離と統計を採用。既定 OFF は見送り** | 既定 OFF は JS K1〜K4 で 1.78〜4.80x 退行。固定 guard/2x/4x も全体では基準を満たさず（下記）、既定は BASE の adaptive を維持。opt-in 実験モードのみ残す |
| D | #98 `alias-mem` / `stack-sroa` の反例、独立 `stack-sroa` 候補 | **#98 は不採用。独立候補も見送り（回帰テストのみ採用）** | #98 は trap 消去・trap 時メモリ改変を実測。独立候補も R が区間内 trap で中間 store を削除する P0 を実測したため、実装・配線・専用テストを削除。BASE の既存 alias 解析が安全であることを固定する回帰テストは採用 |
| E | #100 SIMD 補強 | **追加 use は見送り、回帰テストと既存バグ修正を採用** | #98 からの追加 use 0 件。f64x2 mask / typed zero の既存誤変換修正は正しさの改善として採用 |
| R | 独立レビュー | **P0/P1 なしで最終承認** | P0（stack-sroa trap）、P2（Shape B checked unroll のスコープ、loop カウンタ欠落）を実測指摘、修正後に再実測して解消確認。残件は P3 のみ |

## 3. Alias 反例の結果

### 3.1 必須 WAT（指示書そのまま）

```wat
(module
  (memory 1)
  (func (export "f") (param $p i32) (result i32)
    local.get $p
    i32.load
    local.get $p
    i32.const -1
    i32.add
    i32.load offset=1
    i32.add))
```

| 構成 | p=0 | p=1 |
|---|---|---|
| 元 Wasm（Node v26.15.1 / V8） | OOB trap | 0 |
| BASE 既定 | OOB trap | 0 |
| #98 `alias-mem` 単独 | **trap せず 0 を返す（誤変換）** | 0 |
| 最終候補 既定 | OOB trap | 0 |
| 最終候補（`stack-sroa` は unknown rule として拒否） | OOB trap | 0 |

#98 の IR では 2 回目の `v4 = i32.load offset=1 addr=v3` が消え `v5 = i32.add v1, v1` に置換されていた。原因は `alias_normalize` が `i32.add/sub` の `-1` と `memarg.offset=1` を mod 2^32 で畳み、実効アドレス 2^32 の非 wrap 加算による trap を最初の load と同一視したこと。BASE の既存 `phase10_mem_disjoint` は同一 SSA/同一定数・同一生 offset・no-wrap を必須とし、この穴がないことを追加 whitebox で固定した。

### 3.2 追加 11 ケース（順序反転・store→load・上書き削除・trap 時メモリ・巨大 offset）

生データ: `.local/phase19-r2/d/alias/suite-results.json`（138 レコード = 11 ケース × 6 構成 × p 値）。集計:

| 構成 | 不一致 |
|---|---:|
| BASE 既定 | 0 / 23 |
| #98 既定 `all` | 0 / 23 |
| #98 `alias-mem` 単独 | **6 / 23**（01,02,03,08,09,10） |
| #98 `stack-sroa` 単独 | **1 / 23**（09: 中間 trap store 削除、trap 消去・mem[0]=44） |
| 独立 SROA 候補 | 当初 23/23 一致だったが、R の別反例（区間内 OOB load 後に後続 store）で P0 を実測したため不採用 |
| 最終候補 既定 | 0 / 23 |

#98 `alias-mem` の誤変換例: 03/08 は trap は残るが先行 store が削除され trap 時 `mem[0]` が `0x11223344` → `0`。09 は trap 自体が消え `mem[0]=44`。これらは「変位の mod 2^32 一致だけで同一アドレス・非 trap を証明しない」ことの実証。

R の P0 反例（独立 SROA）: shadow-stack 風に `base+0` へ 1, 2 を store、`base+65536` を load して trap させた後に `base+0` へ 3 を store。元 Wasm / 最終候補既定は trap 後 `mem[0]=2`、旧 `stack-sroa` ON は `mem[0]=1`。修正ではなく実装撤去で解消した。

## 4. 実測比較表

条件: Apple M4 / Node v26.15.1 / release 設定 / 同一ホスト / warmup 15 + 30 samples × 3 sets（1 設定 90 サンプル、順序交互）。測定中の他重いジョブなし。loadavg は開始 5.30 / 終了 5.35（macOS の他プロセス由来で完全な quiet ではないため、小差はノイズとして扱う）。生データ: `.local/phase19-r2/perf-js-final/{summary.json,summary.tsv}`、`.local/phase19-r2/perf-base-vs-final.{json,tsv}`、`.local/phase19-r2/dedicated/hash_mix_results.json`。

### 4.1 JS（bundle、中央値 ms / ref 比）

`ref` は無指定既定（BASE と同じ guarded adaptive loop）。core4 と K1〜K4 の 8 ワークロード。

| 設定 | arith | branch | memory | call | K1 i32x4.sum | K2 f32x4.axpy | K3 i32x4.dot | K4 v128.copy |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| ref（既定） | 0.742 | 0.278 | 0.254 | 0.746 | 0.033 | 0.068 | 0.050 | 0.040 |
| loop-off | 0.743 (1.000x) | 0.278 (1.000x) | 0.254 (1.000x) | 0.745 (1.000x) | 0.158 (**4.802x**) | 0.120 (**1.781x**) | 0.106 (**2.107x**) | 0.107 (**2.679x**) |
| loop-guard | 0.742 (1.000x) | 0.278 (1.000x) | 0.250 (0.981x) | 0.745 (0.999x) | 0.038 (**1.166x**) | 0.060 (0.884x) | 0.045 (0.901x) | 0.032 (0.807x) |
| loop-unroll2 | 0.744 (1.002x) | 0.278 (1.000x) | 0.249 (0.981x) | 0.742 (0.995x) | 0.041 (**1.237x**) | 0.073 (1.080x) | 0.052 (1.035x) | 0.028 (0.690x) |
| loop-unroll4 | 0.753 (1.015x) | 0.283 (1.015x) | 0.253 (0.996x) | 0.753 (1.010x) | 0.066 (**2.015x**) | 0.107 (**1.588x**) | 0.109 (**2.176x**) | 0.041 (1.024x) |
| demand-i64 | 0.753 (1.015x) | 0.283 (1.015x) | 0.253 (0.996x) | 0.753 (1.010x) | 0.033 (1.016x) | 0.069 (1.016x) | 0.048 (0.958x) | 0.040 (1.001x) |
| all（既定 loop + demand-i64） | 0.746 (1.005x) | 0.278 (1.000x) | 0.253 (0.994x) | 0.746 (1.000x) | 0.033 (1.001x) | 0.067 (0.998x) | 0.045 (0.894x) | 0.040 (1.000x) |

- core4 は全設定で生成物が ref と同一（loop-off も core4 には適用されず no_effect）。demand-i64 / all の core4・K1〜K4 は生成物同一で、上記の ±5% 程度の変動は同一コードに対する測定ノイズ。
- loop-guard は K2/K3/K4 で 10〜19% 改善するが K1 が 16.6% 退行。loop-unroll2 は K4 を 31% 改善するが K1 23.7%・K2 8.0% 退行。loop-unroll4 は K1/K2/K3 が 1.59〜2.18x 退行。したがって既定は adaptive を維持し、固定モードは opt-in 実験に留める。
- split / lazy も同方向（生データ参照）。例: loop-off の K1 は split 4.821x / lazy 4.718x、loop-unroll4 の K3 は split 2.188x / lazy 2.018x。

### 4.2 生成サイズ（JS bundle、K1〜K4）

| 設定 | K1 .mbt / wasm bytes | K2 .mbt / wasm | K3 .mbt / wasm | K4 .mbt / wasm |
|---|---:|---:|---:|---:|
| ref（既定） | 65,612 / 4,470 | 78,162 / 9,536 | 72,313 / 6,443 | 69,483 / 5,364 |
| loop-off | 54,535 / 1,802 | 57,733 / 3,692 | 56,331 / 2,583 | 54,597 / 1,834 |
| loop-guard | 59,377 / 2,805 | 66,135 / 5,668 | 62,898 / 3,932 | 60,448 / 3,010 |
| loop-unroll2 | 63,948 / 4,034 | 74,600 / 8,300 | 69,671 / 5,711 | 65,301 / 4,192 |
| loop-unroll4 | 67,954 / 5,293 | 82,402 / 11,071 | 75,894 / 7,598 | 69,483 / 5,364（no_effect） |
| demand-i64 / all | ref と同一 | ref と同一 | ref と同一 | ref と同一 |

既定 OFF はサイズを大きく削減するが実行時間が 1.78〜4.80x 退行するため採用しない。固定倍率はサイズ・時間とも基準を満たさない。

### 4.3 BASE との比較（無指定既定 vs BASE、wasm ターゲット）

`tools/perf_compare/run.mjs --baseline ccbb76a7... --suite all --target both` の結果。生成 wasm バイトは全 8 ワークロードで BASE と同一。

| workload | BASE ms | 最終候補 ms | 候補/BASE | wasm bytes（BASE / 候補） |
|---|---:|---:|---:|---:|
| arith | 0.8056 | 0.8076 | 1.002x | 3,870 / 3,870 |
| branch | 0.2784 | 0.2784 | 1.000x | 3,902 / 3,902 |
| memory | 0.2513 | 0.2513 | 1.000x | 4,032 / 4,032 |
| call | 0.8022 | 0.7656 | 0.954x | 4,021 / 4,021 |
| K1 i32x4.sum | 0.0629 | 0.0613 | 0.974x | 6,472 / 6,472 |
| K2 f32x4.axpy | 0.1408 | 0.1396 | 0.991x | 8,881 / 8,881 |
| K3 i32x4.dot | 0.1242 | 0.1245 | 1.002x | 7,590 / 7,590 |
| K4 v128.copy | 0.0231 | 0.0231 | 1.000x | 7,326 / 7,326 |

JS も R が同梱 8 ワークロードで ref の生成物が BASE と 8/8 完全一致することを確認しており、既定の JS 実行性能・サイズは BASE と同等。変換時間は harness が `transpile_ms` を記録（例: ref の K1 約 42 ms、全設定 38〜46 ms で設定間の有意差なし）。最大 RSS は本ハーネスでは未測定。

### 4.4 専用カーネル

上記 1.1 の `hash_mix` のみ demand-i64 が発火。K1〜K4/core4 では demand-i64・stack-sroa（削除前の検証時）とも no_effect。実アプリ（DuckDB / unkernel）での計測は、必要な wasm-tools / Linux 環境・実バイナリが手元に無く未実行。

## 5. コマンド別 PASS / FAIL / 未実行

| コマンド | 結果 |
|---|---|
| `moon fmt` / `moon info`（差分確認） | PASS（整形・インターフェース差分を確認） |
| `moon check --deny-warn` | PASS |
| `moon test --target native` | PASS 1,439 / 1,439（最終コード 8d0ca49。R が最終ツリーでも確認） |
| `moon test --target js` / `wasm` / `wasm-gc` | PASS 各 1,392 / 1,392（R が 4371ff6 で debug 実行、親が最終コード 8d0ca49 の release で実行） |
| `moon test --target all --release` | PASS native 1,439 / wasm 1,392 / wasm-gc 1,392 / js 1,392（すべて failed 0、最終コード 8d0ca49） |
| `node --test tools/phase19/harness.test.mjs` | PASS 12 / 12 |
| `node tools/loop_unroll/run.mjs`（既定 adaptive） | PASS checks=407 failures=0 |
| R の loop 11 構成差分（checked/guarded/倍率、V8 比較） | PASS 319 / 319（4371ff6。loop 本体コードは 72ee353 と同一） |
| R の i64 差分（`i64test.wat` 32 関数、V8 比較） | PASS 19,539 / 19,539（4371ff6。demand-i64 コードは 72ee353 と同一） |
| `tools/phase19/bench_configs.mjs --suite all --target js --js-modes bundle,split,lazy --sets 3 --warmup 15 --iters 30` | PASS 全 7 設定・全レコード checksum 一致（225 行） |
| `tools/perf_compare/run.mjs --baseline ccbb76a7... --suite all --target both ...` | PASS（wasm 8 + JS 8×4 レコード） |
| 専用 `hash_mix` 交互計測 | PASS（90 samples × 2、出力一致） |
| `moon run --target native tools/ssa_e2e -- --oracle engine --self-check` | 未実行（時間・環境の都合。CI は Linux で実行） |
| `moon run tools/eval_order_regression --target native` | 未実行 |
| `moon prove`（CI は 49 goals ratchet） | 未実行（手元に z3 が無い） |
| spec conformance（`tools/spec_runner`、wabt + wasm spec fixtures） | 未実行（fixtures / wasm-tools が手元に無い） |
| SIMD probe（`tools/simd_spec`） | 未実行 |
| roundtrip / wasm5 oracle | 未実行（Rust ビルド環境・fixtures 未準備） |
| DuckDB legacy EH / SQL（`tools/duckdb_legacy_eh`） | 未実行（README 上 Linux + wasm-tools 必須、手元 macOS に wasm-tools なし） |
| CI 固定 moon `0.1.20261207/18` での再実行 | 未実行（手元は `0.1.20261126`） |

### 5.1 `moon test --target all --release`

最終コード `8d0ca49` で実行し EXIT 0:

```
Total tests: 1392, passed: 1392, failed: 0. [wasm]
Total tests: 1392, passed: 1392, failed: 0. [wasm-gc]
Total tests: 1392, passed: 1392, failed: 0. [js]
Total tests: 1439, passed: 1439, failed: 0. [native]
```

## 6. 独立レビューと残課題

独立レビュアー R（実装不参加）が `ccbb76a7..5340785` と修正後 `4371ff6` をレビューした。

- **P0（blocker）**: 独立 `stack-sroa` が区間内の OOB load で trap する前に削除した中間 store を観測できなくし、trap 後メモリを `mem[0]=2` → `1` に変えた。→ 実装・配線・専用テストを撤去し、既定/`all` が元 Wasm と一致することを R が再実測。回帰テスト（BASE の alias 安全性）は保持。
- **P2**: Shape B（do-while）の checked unroll で `let` 参照の bottom 条件が新鮮なブロック外に出て未定義参照になっていた。→ コピーと条件を同一ブロック内に置くよう修正し、回帰テスト追加。R が生成コードを再確認。
- **P2**: loop 系の適用件数が CLI に無く、harness が `artifact_diff_only` のまま effective にしていた。→ `LoopTransformStats` を追加し、`loop-guard` / `loop-unroll2` / `loop-unroll4` / `loop-unroll-adaptive` を `ssa_simplify=[...]` に出力。smoke で `applied_and_artifact_diff` を確認。
- **P1**: 公開 API `SsaOptions::default()` / `transpile()` の既定が CLI/BASE と異なり loop OFF のままだった。→ `SsaOptions::default()` に `loop-guard` / `loop-unroll-adaptive` を追加し、既存テストの期待値を「15 規則 + BASE loop mode」へ更新。R が K1 で API 既定の規則列・生成物が BASE と IDENTICAL、明示 `all` とは DIFF であることを実測。
- **P3（すべて解消）**: CLI help/コメントを新既定（無指定 = legacy15 + loop 既定、`all` = legacy15）に修正。残る軽微事項は以下のみ:
  1. `loop-unroll2` と `loop-unroll-adaptive`、`loop-unroll4` と `loop-unroll-adaptive` の同時指定はエラーにせず正規化順で adaptive が勝つ（2x+4x のみ明示エラー）。opt-in の診断用のため優先順位をこの文書で明記するに留めた。
  2. harness の fake runner に削除済み `stack-sroa` の分岐が残る。E2E の error 経路は `staleReportReason` 単体テストで補完。
  3. `LowerStats.loop_copies` は集計するが CLI 未出力（`loop_unroll_applied` は出力）。
  4. 実アプリ・DuckDB・unkernel、CI pin ツールチェーン、上表の未実行 CI 群は残課題。

R の最終判定: **P0/P1/P2/P3 の残指摘なし、最終承認可**（コードツリー `8d0ca49` / 作業履歴ブランチ `1988a84` と同一ツリー）。

## 7. ブランチ・コミット・PR 案

- 最終統合ブランチ: `feat/phase19-selection`（BASE `ccbb76a7` から 4 コミットに整理）
- 作業履歴ブランチ: `feat/phase19-r2-integration`（15 コミット、レビュー修正と SROA 撤去の経緯を含む。HEAD `72ee353`）
- PR 本文案: `.local/phase19-r2/PR_BODY.md`（ローカル成果物、コミット対象外）
- push・PR 作成・マージ・#98 への変更は行っていない。
