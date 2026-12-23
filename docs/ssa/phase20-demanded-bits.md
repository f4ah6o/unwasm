# Phase 20 (B): Advanced Demanded Bits（`demand-i64` 拡張）

- BASE: `3a6ad82bd97108cebaa1b2e99df7f8ed7414fb09`
- 対象: `internal/ssa_pass/demand_i64.mbt`（解析・計画）と whitebox テスト、lower/wiring は同ブランチの `1b77743`、printer 修正は `e1e9ec8` に含まれる（作業中は Parent 適用パッチとして分離していた）
- 既定は **opt-in のまま**（`--ssa-simplify=...,demand-i64`）。実アプリ（DuckDB / unkernel）の実 wasm は手元に無く未確認。
- 参照: `docs/ssa/phase19-selection.md`（Phase 19 の 6.1x は専用 `hash_mix` 20M、core4/K1-K4 は no_effect）。

## 1. 解析拡張（安全と確認できたもののみ）

Phase 19 の 2bit マスク（bit0=下位 32bit、bit1=上位 32bit）と単調不動点は維持し、次を追加した。

| 拡張 | 内容 | 安全性の根拠 |
|---|---|---|
| 制御フロー（phi） | `block`/`loop`/`if`/`try` の領域引数・結果・Yield・分岐引数へ需要を伝播。Loop は入口引数と backedge の両方 | 合流・運搬の全 incoming の和集合。上位観測が一つでもあれば full が戻る |
| ループ運搬 local / Int slot | 状態値がすべて下位需要の i64 可変 local は slot を Int で運搬（`narrow_state_locals`） | 全状態値・代入値・初期値に上位需要が無いことを検査。Int は下位 32bit を保持 |
| `select` | 出力需要を両辺へ伝播。狭めた select は Int の `if` | 両辺は評価済み。純粋・非 trap。狭めた値は元の定義位置で 1 回評価 |
| `local.get/set/tee` | LocalSet は full を強制しない。LocalTee の結果需要を値へ伝播 | 状態は SSA 値の別名。Int slot は下位のみ観測される状態値だけ |
| `i64.store8/16/32` | 値に下位需要のみ伝播 | 書込みが観測するのは下位 8/16/32bit。lower は `.to_int64().to_int()` で下位を保存 |
| `i64.load8/16/32_s/u` | 同じバイト幅の i32 load へ写して狭める | アクセス幅 1/2/4B と trap 境界が元の load と同一。64bit `i64.load` は 8B trap 幅が変わるため対象外 |
| `i64.extend8/16/32_s` | 下位 32bit を i32 符号拡張（extend32_s は恒等）で再構成 | 結果は入力下位 32bit のみに依存。full 側の extend も入力を `.to_int64()` で符号拡張して元の i64 演算を保持 |
| 定数 shift 0 | `i64.shr_s/shr_u/rotl/rotr` のシフト量が 0 (mod 64) なら恒等として狭める | Wasm のシフト量は mod 64 |
| 動的 `i64.shl` | 範囲解析がシフト量を 0..31 と証明した場合だけ `@rt.i32_shl` で狭める | 0..31 では i64.shl の下位 32bit と i32 shl が一致。証明不能は full |
| `drop` | 値を観測しないので full を強制しない | 副作用なし（元の値の定義は lower の DCE/trap 規則が保持） |

`i64.shl` の定数シフト量は従来どおり定数を式へ埋め込み、他参照が無ければ let を省略する。
`i64.shl` の 32..63 では結果の非零ビットが入力下位 32bit のみから出るため、full 出力でも入力を下位需要にできる（full の shl は入力を `.to_int64()` で符号拡張）。

### 対象外・拒否理由

- **use**: opcode は狭小化可能だが、上位 bit を観測する use（i64 比較・eqz・右シフト・除算・剰余・call 引数・global.set・return・64bit store 等）が一つでもある。
- **control-flow**: 関数引数・領域引数・構造出力（loop 運搬値そのもの等）で、slot を Int にできないもの。
- **opcode**: `i64.load`（64bit）、`i64.div/rem`、call 結果など opcode が対象外のもの。trap は元の i64 文として残す。
- **unknown-range**: 動的 `i64.shl` のシフト量範囲が 0..31 と証明できないもの。
- **unused**: 需要 0。

## 2. 統計（CLI の `ssa_rejected` に `demand-i64:*` キーとして出力）

`DemandI64Plan.stats` に値単位で集計する。`i64_ops = narrowed + elided_consts + rejected_opcode + rejected_use + rejected_control_flow + rejected_unknown_range + rejected_unused + rejected_other` が不変条件。
`remaining_bigint_ops = i64_ops - narrowed - elided_consts`（フル幅で残る i64 定義の上界。未使用値も含む）。
`narrow-state-locals` は Int slot 化した i64 可変 local の数。

| 対象 | i64_ops | narrowable | narrowed | wraps | state locals | remaining | opcode | use | control | unknown-range | unused |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| core4 + K1〜K4（8 本） | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `hash_mix`（20M カーネル） | 7 | 7 | 7 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| 合成パターン集（10 関数） | 47 | 40 | 33 | 5 | 0 | 14 | 1 | 7 | 4 | 0 | 2 |
| DuckDB/unkernel 代表合成（6 関数） | 49 | 34 | 28 | 4 | 0 | 21 | 0 | 6 | 11 | 0 | 4 |
| ループ・ベンチ合成（7 関数） | 66 | 47 | 48 | 6 | 2 | 18 | 0 | 7 | 7 | 0 | 4 |

- core4/K1〜K4 は i64 演算自体が無く、ON/OFF の生成物は同一（no_effect）。改善として扱わない。
- 実アプリの wasm は無いため、代表合成は BIGINT 集計（i64 返し／wrap 返し）、hash、partial load/store、select/if 合流、i64 比較、動的 shl、extend 連鎖を模したもの。DuckDB/unkernel 実測は **未確認**。
- `rejected_use` が合成カーネルで最多の実質拒否理由。実アプリでは BIGINT の比較・64bit store・call 境界が上位観測になりやすいと推測されるが、実測未確認。

## 3. 正当性検証

- whitebox: 解析テスト 14 本（既存 12 更新 + 新規 8 追加、計 220 tests in `internal/ssa_pass` PASS）。stats 不変条件、select/local/loop/if、partial load/store、extend、動的 shl の range 証明、shr/rot 0、Int slot、拒否分類を固定。
- lower whitebox（同ブランチに含まれる）: partial load が `load_i32` になり `i64.load` は `load_i64` のまま、store32/8 の `.to_int64().to_int()`、narrowed select の Int `if` を固定。
- E2E（`.local/phase20-b/e2e/`）: 35 関数 610 ケースの V8 生 wasm オラクル比較。ON / OFF / オラクルが **610/610 一致**。
- trap E2E: 27 ケース × ON/OFF = 54 実行。load32/16/8/64 と offset=1 の境界（ちょうど収まる／1B はみ出す）、store32/16/8/64 の同境界、`div_chain` / `div_drop` / `rem_chain` が **54/54 オラクル一致**（trap は trap、非 trap は値一致）。narrowed add の入力に div があっても div 文と trap は残る。
- 評価順序: 狭小化は各 SSA 値の元の定義位置で 1 回だけ Int として評価し、wrap や select・分岐へ複製しない。select の両辺は評価済みの値（または pure 式のみ）として保持。
- JS 意味: 狭小化は下位 32bit のみを Int（32bit）で計算し、full 文脈では `.to_int64()`（符号拡張）で i64 に戻す。64bit を無条件 Number 化しない。`Math.imul` / `@rt.i32_shl` は下位 32bit の mod 2^32 意味に一致。

## 4. 性能（Apple M4 / Node v26.15.1、5,000,000 反復、プロセス起動込み、release JS）

同一時間帯に ON/OFF/BASE を交互順序で測定（warmup 2 + 9 samples × 3 sets、中央値 ms）。他エージェントの負荷で絶対値は Phase 19 より大きいため、同一実行内の比を参照。

| kernel | BASE demand ON | 新 demand ON | demand OFF | 新ON / OFF | 新ON / BASE ON |
|---|---:|---:|---:|---:|---:|
| `hash_mix` | 88.309 | 84.978 | 495.427 | 0.172（5.8x） | 0.962 |
| `acc_wrap`（i64 ループ運搬・wrap） | 76.759 | 52.986 | 82.290 | 0.644（1.55x） | 0.690 |
| `acc_full`（i64 返し BIGINT 集計） | 89.750 | 110.264 | 88.029 | 1.253（コード同一・ノイズ） | 1.229 |
| `partial_rw`（load32_s/u + store32 ループ） | 1428.505 | 511.998 | 893.946 | 0.573（1.75x） | 0.358（2.8x） |
| `select_loop`（select/if 合流） | 151.819 | 55.223 | 178.194 | 0.310（3.2x） | 0.364（2.75x） |
| `dyn_shl`（シフト量 `i & 31`） | 216.213 | 159.888 | 219.149 | 0.730（1.37x） | 0.739（1.35x） |

- `acc_full` は ON/OFF の生成 `funcs.mbt` が完全同一（適用 0 相当の BIGINT 集計）で、差は測定ノイズ。改善として扱わない。
- `extend_loop`（extend8/16/32_s 連鎖）は追加のスポット計測で ON 0.05〜0.08s / OFF 0.60〜0.62s（5M、起動込み）。旧実装は extend を狭められず、旧 BASE ON は約 7.6s（負荷時の参考値）。改善は extend と Int slot による。
- 生成 `funcs.mbt` の確認例: `acc_wrap` は `let mut l_2 : Int = 0` の Int ループになり、BigInt リテラル・`BigInt` トークンが消える。`partial_rw` は `load_i32` と `store_i32` の Int 演算になる。`acc_full` は従来の `4294967297L` / BigInt 演算のまま。
- `hash_mix` 20M の Phase 19 基準（186.302 → 30.464ms）から、今回の変更は hash_mix の適用数・生成コードを変えない（7 定義 narrowed + wrap 1）。

## 5. テスト結果

| コマンド | 結果 |
|---|---|
| `moon check --deny-warn` | PASS |
| `moon test --target native`（lower/wiring 込み） | PASS 1,450 / 1,450（うち `internal/ssa_pass` 220、`internal/moon_backend` 310） |
| E2E V8 オラクル（610 ケース、ON/OFF） | PASS 610/610 |
| trap E2E（27 ケース × ON/OFF） | PASS 54/54 |
| `moon test --target all --release` | PASS（解析コミット単体: native 1,447 / wasm 1,400 / wasm-gc 1,400 / js 1,400、failed 0） |
| DuckDB / unkernel 実アプリ | 未実行（実 wasm が手元に無い） |

## 6. lower/wiring の分離と統合

`.local/phase20-b/parent-patch.diff` に次を含む（作業 worktree では一時適用して検証後、元に戻した）:
- `internal/moon_backend/lower_codegen.mbt`: `demand_i64_i64_operand`（Int→i64 符号拡張）、Int state slot の宣言・代入、select/load/store/extend/shr-rot0/dynamic shl の lower、分岐・領域引数・return 相当の変換。
- `internal/ssa_pass/pass.mbt`: `plan.stats_entries()` を `rejected_totals` へ集計（CLI に統計キーを出す。不要ならこの 1 行を外して `stats_summary()` を別出力にしてもよい）。
- `internal/moon_backend/demand_i64_wbtest.mbt`: partial load/store/select の lower 回帰テスト 3 本。

適用後 `moon info` で `internal/ssa_pass/pkg.generated.mbti` を再生成（本ブランチには解析 API の mbti 差分を含む）。

## 7. リスク・残課題

- 実アプリでの適用件数・拒否理由・実行時間は未確認。既定 ON の根拠はまだ無く opt-in を維持。
- Int state slot は「その local の全状態値・代入値・初期値が下位 32bit 需要のみ」を条件とする。条件を満たさない local（`acc_full` 等）は従来の i64 slot のまま。
- full 文脈への変換は符号拡張 `.to_int64()`。下位 32bit だけが観測されることを解析が保証する文脈（partial store、分岐/結果コピー、extend/shl>=32 の入力、Int slot 代入）に限定している。将来 full 文脈へ広げる場合は range 証明と再監査が必要。
- 動的 `i64.shl` の range 証明は `analyze_ranges` の fact に依存し、証明不能なら full に落ちる（安全側）。
- 64bit `i64.load` は trap 幅が 8B のため対象外。partial load は同じバイト幅の i32 load のみ。
- 測定は他エージェントと共有のホストで負荷が高く、短いカーネルの絶対値はノイズを含む。`acc_full` のように生成物同一のケースは差を改善として扱わない。


## 7. 独立レビュー指摘

- P1（修正済み）: narrowed i64 定数が式へ inline されると printer が `11.to_int64()` を生成し、MoonBit が Double リテラルとして字句解析してビルド不能になっていた。`MethodCall` のレシーバ描画を既存 `recv_str` に変更し、`(11).to_int64()` を生成するよう修正（`e1e9ec8`）。最小 WAT で生成物の JS ビルドと V8 実行値一致を確認。
- P3（未修正・既知）: `ssa_rejected` に `demand-i64:i64-ops` 等の非拒否統計も混ざる。CLI の可視化用であり、拒否理由だけを機械集計する場合はキー名で区別する必要がある。
