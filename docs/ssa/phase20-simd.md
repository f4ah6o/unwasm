# Phase 20 SIMD 正当性・最適化レポート（Agent C）

- BASE: `3a6ad82bd97108cebaa1b2e99df7f8ed7414fb09`
- Branch: `feat/phase20-c-simd`（worktree `.worktrees/p20-c`）
- テスト/ツール commit: `a013ddc5dd4e151c49f10559e0abe0241717054c`
- 環境: macOS 26.5 arm64 / Apple M4 / Node `v26.15.1` (V8 14.6) / moon `0.1.20261126 (ccd306a)` / wabt 1.0.42（`wat2wasm` / `wast2json`）。`wasm-tools` は不在。
- 計測中は Agent A の DuckDB JS ビルド等で loadavg が 44〜85 と高く、K1〜K4 の実行時間は判定に使っていない。数値は必ず負荷とセット別中央値を併記する。

## 1. 結論

- 既存 SIMD 実装（typed F32/F64 lane + RepPacked fallback + demand mask）の正当性は、公式 Wasm SIMD spec 58 ファイルと新規の V8-oracle edge suite で Native / Wasm / Wasm-GC が全件一致した。新規の誤変換は **Native / Wasm / Wasm-GC では 0 件**。
- **JS-only の既知差分（未修正）**: `f32` の signaling NaN payload が MoonBit JS の `Float`（JS Number）境界で quiet 化される。typed Float lane を通る `f32x4.abs` / `neg`（sNaN 定数・ロード）、`f32x4.splat(sNaN)`、`f32x4.replace_lane(sNaN)` で payload が保存されない。これは Phase 19 #100 の typed lane 導入以前からの JS Number 制約（公式 spec の既知 1 件と同じ根）が、typed lane 全体に及ぶもので、最小修正では解消できない。詳細は §4。
- 性能は、ループ内 `v128.const` を `@simd.i32x4_const` + `@simd.f32x4_extract_lane`（JS では BigInt 定数 + 4 回の Float 抽出）で毎回再生成していた点を、`Lit(V128Bits)` の直接ビット再解釈に変えることで **JS median 2.995 ms → 0.079 ms（約 38 倍、checksum 一致、BigInt token 24→0）** に改善できることを実測した。修正は `internal/moon_ast/simd_scalar_typed.mbt` に必要なため branch には入れず、`.local/phase20-c/parent-patch.diff` に専用回帰テストと共に保存した。
- 既存 K1〜K4 は wasm 生成バイトが 8/8 同一、JS bundle は K2 のみ 9,536→9,112 B。高負荷のため実行時間の改善は主張しない（no_effect / 測定不能）。

## 2. 正当性検証

### 2.1 公式 Wasm SIMD spec（wg-2.0、58 ファイル / 307 module blocks）

`tools/simd_spec/spec_test_manifest.tsv` の 58 ファイルを `WebAssembly/spec` tag `wg-2.0` から取得し、全ファイルの sha256 が manifest と一致することを確認した（`.local/phase20-c/simd_spec/wast`）。`wast2json` で JSON 化し `tools/spec_runner`（strict SSA）で実行。

| 構成 | Transpile/Compile | assert_return | assert_trap | assert_invalid | 備考 |
|---|---:--|--:|--:|--:|--:|:--|
| BASE native | 307/307 | 24,281/24,281 | 54/54 | 669/669 | 全件 PASS |
| BASE js | 307/307 | 24,280/24,281 | 54/54 | 669/669 | 既知 1 件（`simd_splat_m0` の f32 sNaN 引数境界） |
| parent patch 適用後 native | 307/307 | 24,281/24,281 | 54/54 | 669/669 | 回帰なし |
| parent patch 適用後 js | 307/307 | 24,280/24,281 | 54/54 | 669/669 | 回帰なし（既知 1 件のみ） |

- `tools/simd_spec/check_table.py` も実行し `RESULT: PASS (total=236, duplicates=0, missing=0, extra=0)`。
- 公式 spec は `tools/spec_runner` が公式サポートする `js` / `native` のみで実行。Wasm / Wasm-GC は下記 edge suite で一時緩和により実行した。

### 2.2 Phase 20 edge-case differential suite（V8 oracle）

`tools/simd_spec/phase20/gen_phase20_edge_cases.py` が V8 で同じ module を実行して期待値を作り、`phase20_*.wast` を生成する。各関数は主に 1 lane だけ `extract_lane` して返し、部分 lane demand を直接通す。

- 対象: f32x4 / f64x2 の add/sub/mul/div/sqrt/abs/neg/min/max/pmin/pmax/ceil/floor/trunc/nearest、比較 mask（i32 語・i64 ペア両方で抽出）、splat/replace_lane、saturing conversion（trunc_sat f32→i32 s/u、f64→i32 s/u zero、convert、promote/demote）、i32x4/i64x2/i16x8/i8x16 の算術・飽和・シフト・比較・bitmask/all_true/any_true、dot、extend/extmul/narrow、shuffle/swizzle、bitselect/bitwise、F32/F64/I32/I64 の cross-representation 連鎖、select。
- NaN は算術演算結果に `nan:arithmetic`（canonical/arithmetic の許容集合）を使い、ビット保存必須の abs/neg/pmin/pmax/reinterpret は整数ビットの完全一致で検査する。符号付きゼロ・subnormal・infinity・丸めはビット一致。
- メモリ: `v128.load` の 16 バイト境界を 1 lane 需要でも保持（65521 で trap、65520 で成功）、未使用 lane の OOB、drop された load、`i32x4.add(load, const)`、F32/F64 typed load、`v128.store` の事前検査（部分書き込みなし）、select 両オペランド評価、if/loop 内の branch-local load、trap 前 store の永続、memory.grow 後の新ページアクセス。

結果（parent patch の有無で同一。下表は after 実行）:

| target | assert_return | assert_trap | 差分 |
|:--|--:|--:|:--|
| native | 2,617/2,617 | 21/21 | 0 |
| wasm | 2,617/2,617 | 21/21 | 0（spec_runner の target 検証を一時緩和） |
| wasm-gc | 2,617/2,617 | 21/21 | 0（同上） |
| js | 2,607/2,617 | 21/21 | **10 件すべて f32 sNaN payload（§4）** |

- Wasm / Wasm-GC は `tools/spec_runner/main.mbt` の `--target` 検証を一時的に `wasm` / `wasm-gc` 許可へ変えて実行し、検証後は元へ戻した。恒久変更は入れていない。
- `phase20_memory` には `v128.load` した sNaN を `f32x4.abs` して整数 lane 抽出する `load_abs_l0` を追加。native/wasm/wasm-gc は一致、js のみ不一致（下記）。
- spec_runner は `assert_trap` を独立テストにし、stateful な returns テストから trap を飛ばすため trap 後のメモリを観測できない。これを補うため `tools/simd_spec/phase20/run_trap_state_diff.mjs` で V8 と生成 JS パッケージを action 単位で比較し、**25/25 actions 一致**（store→OOB load 後の値、失敗 v128.store の部分書き込みなし、select/if/loop trap 後の不変、grow 後の値）。checksum は全 target・全 suite で一致。

## 3. メモリ意味論の確認事項

- 単一 lane だけを要求する `extract_lane` でも `v128.load` は `check_v128`（16 バイト）を先に発行する。F32/F64 typed load も同じ（`eval_float_lanes` の `MemLoad(V128)` は demand に関係なく全幅検査）。`phase20_memory` の `load_l0_at_65521` / `fload_l0_at_65521` / `dload_l0_at_65521` が trap、65520 開始の成功ケースが値を返すことで固定。
- demand mask=0（`drop (v128.load ...)`）でも trap を保持（`load_drop_at_65521` が trap）。
- select は両オペランドを評価するため、片方が OOB なら条件に関係なく trap（`sel_oob_*_cond0/1`）。if/loop 内の load は選択された経路でのみ評価される（`if_load_cond` / `if_load_else` / `loop_oob`）。
- trap 前の store は永続し、trap する `v128.store` は部分書き込みを行わない（`run_trap_state_diff.mjs` 25/25）。
- `memory.grow` 後の新ページへの `v128.load` / `v128.store`、旧アドレスのデータ保持を確認（`grow_one_then_load` / `grow_one_then_store_load` / `store_grow_load` / `grow_then_oob`）。

## 4. 見つけた不具合と未修正の JS-only 制約

### 4.1 JS の f32 sNaN payload quiet 化（P0/P1 候補、未修正）

- 再現: `python3 tools/simd_spec/phase20/gen_phase20_edge_cases.py` → `wast2json` → `moon run --target native tools/spec_runner -- --spec-json-dir ... --target js`。
- 失敗ケース:
  - `phase20_f32`: `f32_abs_nan_l0/l1`（sNaN 定数に `f32x4.abs`）、`f32_splat_snan_l0..3`（sNaN を `f32x4.splat`）、`f32_replace_0_snan_l0/l1`・`f32_replace_1_snan_l1`（sNaN を `f32x4.replace_lane`）。実際は `f32_neg_nan` も同根で失敗する（spec_runner の表示は先頭 8 件）。
  - `phase20_memory`: `load_abs_l0`（メモリ上の sNaN を `v128.load` → `f32x4.abs` → `i32x4.extract_lane`）。
- 期待（V8 / Native / Wasm / Wasm-GC）: `0x7fa00001` 等の sNaN payload を符号操作後も保持。JS 実測: `0x7fe00001` 等に quiet 化。
- 原因: typed F32x4 はレーンを MoonBit `Float` で保持する。JS の `Float` は JS Number であり、`Float::reinterpret_from_int` / `@simd.f32x4_extract_lane` / `load_f32_unchecked` が f32 sNaN を f64 NaN へ変換する際に quiet bit を立てる。以降の `reinterpret_as_int` や abs/neg の符号ビット操作では payload を復元できない。splat/replace_lane のスカラー `Float` 引数も同じ境界を通る。
- 影響範囲: f32 の bit-preserving 演算（abs/neg）と整数ビット抽出、および sNaN を typed Float lane に載せるロード・splat・replace_lane。f64 は JS Number が 64bit のままなので本 suite では一致する。
- なぜ未修正か: JS で f32 sNaN payload を保持するには typed `Float` レーンを使わず Int 語レーン（RepI32x4）か RepPacked に留める必要があり、F32/F64 typed lane の表現選択・全 codegen に及ぶ。部分修正（abs/neg だけ RepPacked にする等）はロード由来の sNaN を直せず、K2 等の性能を落とすため採用しない。Native/Wasm/Wasm-GC は実 f32/f64 で正しく、差分は JS のみ。
- 公式 spec の既知 1 件（`simd_splat_m0` の f32 sNaN 引数）と同じ根本制約の、typed lane 経路への拡張である。

### 4.2 性能改善候補（parent patch、branch 外）

- `internal/moon_ast/simd_scalar_typed.mbt` の `eval_float_lanes` に `Lit(V128Bits(lo, hi))` ケースを追加し、F32x4 は `Float::reinterpret_from_int(<word>)`、F64x2 は `(<i64>L).reinterpret_as_double()` を demanded lane のみ生成する。従来は `packed_extract_lane` に落ち、`@simd.i32x4_const(...)` と `@simd.f32x4_extract_lane` / `f64x2_extract_lane` を毎回生成していた（JS では BigInt 生成 + 4 回の Float 変換）。
- 専用回帰テスト `simd_typed_const_wbtest.mbt`（f32x4/f64x2 定数オペランドで `Float::reinterpret_from_int` / `reinterpret_as_double` が出て `@simd.*_extract_lane(_s_` と定数 `@simd.*_const` が出ないことを固定）を同梱。
- 保存先: `.local/phase20-c/parent-patch.diff`（`internal/moon_ast/simd_scalar_typed.mbt` + 新規 `simd_typed_const_wbtest.mbt`）。担当外ファイルのため branch には commit していない。適用後 `moon check --deny-warn` PASS、`moon test --target native -p unwasm` 1,441/1,441 PASS、公式 spec native/js 回帰なし、edge suite の結果は §2.2 と同一（JS sNaN は直らない）。

## 5. 性能計測

### 5.1 ループ内 `v128.const` microbenchmark（`tools/simd_spec/phase20/bench_const.mjs`）

`const_kernel.wat`: 64 KiB を `v128.load → f32x4.mul(2.5) → f32x4.add(1.0) → v128.store` するループ。定数はループ内。warmup 15 + 30 samples × 3 sets、各サンプル約 10ms に校正、Node 別プロセス。before は BASE codegen、after は parent patch 適用。checksum は両者 `-2121269248` で V8 と一致。

| 指標 | before | after |
|:--|--:|--:|
| JS median（3 set 中央値 / set 別） | **2.9948 ms** / 2.4318, 2.9948, 3.7965 | **0.0789 ms** / 0.0551, 0.0789, 0.0813 |
| JS 生成物 bytes | 19,278 | 17,294 |
| JS `BigInt` token 数 | 24 | 0 |
| `funcs_scalar.mbt` の `@simd.` 呼び出し | 40 | 0 |
| `Float::reinterpret_from_int` | 0 | 32 |
| `funcs_scalar.mbt` bytes | 10,170 | 9,640 |
| 生成 wasm bytes | 5,875 | 5,875 |
| 元 Wasm median（参考） | 0.0097 ms | 0.0048 ms |

- JS の約 38 倍差は BigInt 演算の消滅に対応し、ノイズ床を大きく超える。wasm は生成バイト同一で、実行時間は高負荷のため改善を主張しない（同一コード）。

### 5.2 既存 K1〜K4（`tools/perf_compare/run.mjs --suite simd`）

- 生成物: wasm bytes は 8/8 で before=after（K1 6,472 / K2 8,881 / K3 7,590 / K4 7,326）。JS bundle bytes は K1 4,470、K2 **9,536→9,112**、K3 6,443、K4 5,364。K2 のみゼロ初期化の BigInt 定数が消えた。
- checksum は wasm / JS の全 K1〜K4 で before=after（K1 142583808 / K2 -1761607680 / K3 3346432 / K4 -263258112）。
- 実行時間: 計測中 loadavg 44〜85（Agent A の DuckDB JS ビルド等）。before/after の同一コードに対する変動が 2 倍を超え、K1〜K4 の有意差は判定不能。**no_effect（生成コード同一）とし、改善・退行の主張はしない**。負荷が下がった後の再測が必要。

## 6. コマンド別 PASS / FAIL / 未実行

| コマンド | 結果 |
|:--|:--|
| `python3 tools/simd_spec/check_table.py` | PASS（236 opcodes, 58 files, 24,281 assert_return / 54 trap） |
| `moon check --deny-warn`（最終 branch） | PASS |
| `moon test --target native`（最終 branch） | PASS 1,439/1,439 |
| `moon test --target native -p unwasm`（parent patch 適用時） | PASS 1,441/1,441（新規 2 件を含む） |
| `moon test --target all --release`（最終 branch） | PASS: wasm 1,392/1,392、wasm-gc 1,392/1,392、js 1,392/1,392、native 1,439/1,439（failed 0） |
| 公式 SIMD spec native（BASE / after） | PASS 24,281/24,281・trap 54/54・invalid 669/669 |
| 公式 SIMD spec js（BASE / after） | PASS 24,280/24,281（既知 sNaN 引数 1 件のみ）・trap 54/54・invalid 669/669 |
| edge suite js | 2,607/2,617（FAIL 10 件は §4 の f32 sNaN のみ）、trap 21/21 |
| edge suite native / wasm / wasm-gc | PASS 2,617/2,617・trap 21/21（wasm/wasm-gc は target 検証の一時緩和） |
| `node tools/simd_spec/phase20/run_trap_state_diff.mjs` | PASS 25/25 |
| `node tools/simd_spec/phase20/bench_const.mjs` | PASS checksum 一致、JS 約 38x（before/after） |
| `tools/perf_compare` K1〜K4 wasm / JS | checksum 一致・生成バイト比較 PASS。実行時間は高負荷で判定不能 |
| 実アプリ（DuckDB / unkernel）SIMD profile | 未実行（Agent A の profile 待ち） |
| `moon prove` / roundtrip / wasm5 oracle | 未実行 |

## 7. 変更ファイル・成果物

- 新規 `tools/simd_spec/phase20/`（commit `a013ddc`）: `gen_phase20_edge_cases.py`、`phase20_{f32,f64,conv,i32,i64,small_int,cross,memory}.wast`、`trap_state_actions.json`、`run_trap_state_diff.mjs`、`const_kernel.wat`、`bench_const.mjs`、`README.md`。
- 新規 `docs/ssa/phase20-simd.md`（本書）。
- branch に SIMD 実装の変更はなし（既存コードの新規誤変換は Native/Wasm/Wasm-GC で 0 件だったため）。`internal/ssa_pass/simd_*.mbt` / `internal/moon_backend/simd*.mbt` は未変更。
- branch 外: `.local/phase20-c/parent-patch.diff`（§4.2）。ローカル計測生データ: `.local/phase20-c/simd_spec/results/`、`.local/phase20-c/perf/`。

## 8. 残リスク

- JS の f32 sNaN payload 保持は未解決（§4.1）。公式 spec の既知 1 件に加え、typed lane 経由の abs/neg/load/splat/replace_lane で差分。JS の仕様適合を厳密にするには F32x4 の表現を JS だけ Int 語/RepPacked に落とす設計判断が必要。
- 公式 SIMD spec の Wasm / Wasm-GC 実行は spec_runner の一時緩和による。恒久対応は spec_runner 側の target 追加が必要（Parent 管理）。
- K1〜K4 の性能は高負荷で未判定。const kernel の改善は parent patch 適用時のみ。
- 実アプリ SIMD の profile と最適化は未実施（Agent A 待ち）。DuckDB/unkernel の SIMD ホットスポットでの typed lane / RepPacked 選択の妥当性は未検証。
