# Phase 19: 実験的最適化（需要ビット/レーン・別名解析/SROA・ループ範囲/展開）

Phase 19 はマスタープロンプトの 3 系統（A: SIMD 表現選択と Demanded Bits / Lanes、
B: Base+Offset 別名解析と Shadow-Stack SROA、C: 構造化 SSI・軽量 SCEV・ループ展開）を、
既存の SSA パイプラインと lower に **独立に ON/OFF できる実験的規則** として追加したもの。
既定の `--ssa-simplify=all`（従来 15 規則）には含めず、明示指定時だけ有効になる。

## 1. 前提と PR #94 / #95 の扱い

- BASE は `8051942f30d01eff6fb7dffeea76d9f3020130cd`（Phase 18d、PR #93 マージ後の main）。
- 調査時点で PR #94（`gemini/perf-general-opt`）と #95（`gemini/perf-wave1-dataview-span-bce-float-expr`）は
  どちらも OPEN・未マージで、内容が重複していた（SIMD scalarization、JS DataView、span BCE、
  inliner、control-flow lowering 等）。機械的なマージは行わず、Phase 19 の実装はどちらのブランチにも
  依存しない。main の生成結果は従来どおり全ターゲット `@simd` 呼び出しと checked memory を使う。
- 共通土台（`2d90cda`）で `PassConfig` / `LowerMemOpts` に実験フラグ、CLI `--ssa-simplify` に
  実験規則名、`SimplifyResult` / `TranspileStats` の実験キー出力を追加した。A/B/C は同じ土台 SHA から
  別 worktree・別ブランチで並行実装した。

## 2. 設定と実行順

| 系統 | 規則名 | 内容 | 既定 |
|---|---|---|---|
| A | `demand` | i64 demanded bits の i32 化と、i32x4/f32x4 の demanded-lane スカラー化 | OFF |
| B | `alias-mem` | Base+Offset 別名解析による store→load / load→load 転送と上書き store 除去 | OFF |
| B | `stack-sroa` | SP フレーム基底の認識と直線区間スロット昇格（中間 store 削除・load 転送） | OFF |
| C | `loop-bce` | スコープ付き範囲事実と軽量 SCEV による counted loop の BCE versioning | OFF |
| C | `unroll` | 単純 counted loop 本体の 1x/2x/4x 複製（端数は既存ガードで処理） | OFF |

CLI 例:

```sh
# 従来どおり（15 規則のみ）
moon run cmd/main --target native -- in.wasm out test/perf
# 1 系統だけ追加
moon run cmd/main --target native -- in.wasm out test/perf --ssa-simplify=all,demand
moon run cmd/main --target native -- in.wasm out test/perf --ssa-simplify=all,alias-mem,stack-sroa
moon run cmd/main --target native -- in.wasm out test/perf --ssa-simplify=all,loop-bce,unroll
# 3 系統すべて
moon run cmd/main --target native -- in.wasm out test/perf \
  --ssa-simplify=all,demand,alias-mem,stack-sroa,loop-bce,unroll
# 実験規則だけ（従来 15 規則なし）
moon run cmd/main --target native -- in.wasm out test/perf --ssa-simplify=none,demand
```

`all` は従来 15 規則の展開であり、`all,demand` のようにカンマ区切りで実験規則を追加できる。
`none` は空。統計サマリは従来 15 キー（`r01=...` から `expr=...`）を常に同じ順で出し、
実験規則は有効化されて統計に現れたときだけ末尾に `demand=`, `alias-mem=`, `stack-sroa=`,
`loop-bce=`, `unroll=` を追加する。拒否理由は `ssa_simplify_rejected` に
`demand:i64-upper-demanded` などのキーで入る。

実行順は `range` → `alias-mem` → `stack-sroa` → 既存 `load-fwd` / `store-elim` / `licm` /
`addr` / `bce` / `expr` → `demand` → `loop-bce` → `unroll`。各パスの後で既存の
`@ssa.verify` を通し、失敗は `SimplifyError` として握り潰さない。

## 3. Agent A: `demand`（需要ビット・需要レーン）

- IR は書き換えず、`@ssa_pass.plan_demand(f, enable)` が lower 向けの表現計画
  （`DemandPlan`）を返す。`demand_pass` は同じ計画の適用数・拒否理由を統計へ返す。
- **demanded bits**: `i32.wrap_i64` を起点に、その use だけが下位 32bit を必要とする i64 値の
  `i64.const` / `add` / `sub` / `mul` / `and` / `or` / `xor` / 定数 `shl` / `extend_i32_s/u` を
  Int 演算・リテラルへ狭める。shift 量は 63 でマスクし、32〜63 の左 shift は下位結果 0 でも
  `expr & 0` で入力評価を保持する。上位ビットを使う別 use、複数 wrap、非定数・右 shift、除算、
  比較、符号拡張、64bit load、引数・call 結果は狭めない（`i64-upper-demanded` / `i64-multi-use` /
  `i64-unsupported` / `i64-leaf` 等）。
- **demanded lanes**: `i32x4.extract_lane` / `f32x4.extract_lane` を起点に、4bit のレーン需要を
  Region 境界・分岐引数・call/global/memory/全幅 store は全需要として逆伝播する。
  単一レーン需要の `splat` / `replace_lane`（同一レーン）/ i32x4 の `add/sub/mul` /
  f32x4 の `add/sub/mul/div` / `v128.const` 連鎖を、必要なレーンだけの Int/Float 式へ lower する。
  f32 は `Float` のまま演算し、mul+add の融合・再結合はしない。const はビット保持
  （`Float::reinterpret_from_int`）。異なるレーン種別の入力は v128 のまま残して境界で
  `@simd.*_extract_lane` する。全 4 レーン必要（`lanes-all-required`）、共有チェーン
  （`lanes-multi-use`）、種別不一致、未対応演算（`lanes-unsupported`）、葉（`lanes-leaf`）は拒否。
- 生成例（`i32.wrap_i64((p0 + 5) * 3)`）: OFF は `5L` / `p_0 + v_1` / `3L` / `v_2 * v_3` /
  `v_4.to_int()`。ON は `(p_0.to_int() + 5) * 3` の 1 式になり BigInt 演算が消える。
  `i32x4.add(splat(p0), splat(p1))` の lane 2 extract は ON で `p_0 + p_1` になる。
- 制限: `i8x16.shuffle` / swizzle の逆写像、異なる lane 幅を跨ぐ需要、f32x4 の min/max/pmin/pmax・
  単項・比較・変換・整数 SIMD shift、ループ運搬値の部分レーン化は初版対象外（安全側に全需要/拒否）。
  f32x4 の NaN payload は演算後ビット列の厳密一致を保証せず、Wasm の arithmetic NaN 自由度内で
  既存スカラー Float 意味論に従う。

## 4. Agent B: `alias-mem` と `stack-sroa`

- **`alias-mem`**: アクセスを `(memory 0, 正規化基底 SSA 値, 定数変位, 幅)` に正規化する。
  `i32.add/sub` の定数連鎖は mod 2^32 で畳み込み、`memarg.offset` は実効アドレス加算として
  別に保持する。同一基底・同一メモリで半開区間が非交差なら NoAlias、不明・別基底・部分重複・
  幅違いは MayAlias として安全側に倒す。非交差 store を跨いで最新の重なる store から同幅・
  同ビット表現（i32/i64/f32/f64/v128 フル幅）の load へ転送し、同一 LoadKind・区間の
  load→load も転送する。上書き store 除去は元 store と上書き store の両方が非 trap
  （BCE または先行アクセスの動的ガード）で、間に元 store を観測し得る load や trap がなく、
  後続 store が全バイトを包含する場合のみ。call / host 再入 / grow / bulk / atomic / sync /
  制御 / lane / trap 演算は障壁。共有メモリではパス全体を拒否（`shared-memory`）。
  候補数は 128 件上限で二乗化を防ぐ（`candidate-limit` / `store-candidate-limit`）。
- **`stack-sroa`**: `global.set g, i32.add/sub(global.get g, 定数)` という定義使用関係から SP
  global を認識し、トップレベルで最初の SP 更新より前の各 `global.get g` 出力を **独立した**
  フレーム基底として扱う（呼び出しや入れ子 global.set を跨いで統合しない）。基底由来の定数
  加減・`local.tee` 別名を正規化し、基底がメモリアクセス・SP 更新・local コピー以外で使われる
  場合はエスケープとして拒否する。SP 更新は「同じ global の get 復元」または「同じ global
  由来基底の ±定数」だけを許可。単一 Region の直線区間を **単一基底セグメント** に区切り
  （異基底は `different-base` で境界）、固定変位・固定幅の非衝突スロットを SSA 値へ昇格する。
  昇格条件は同一セグメントで store が 2 回以上かつ最初の store が BCE/先行ガードで非 trap、
  または store が 3 回以上。最初（非 trap 不証明時）と最後の store は書き戻しとして保持し、
  中間 store だけを削除、最初の store 以降の load を最新値へ置換する。最初の store より前の
  load はゼロ化せず保持し、未知ポインタ・部分幅・lane・call・grow・bulk・atomic・制御・trap
  演算は境界にする。SP 更新は残す。単なる隣接 store→load 1 回は SROA と数えない。
- 制限: SROA は SP の read-modify-write パターンとトップレベル最初の SP set より前の
  `global.get` を必要とし、ネスト領域内の基底取得やループ・分岐を跨ぐ昇格は対象外。
  フレーム基底が一度でもエスケープすると関数全体を拒否する。最初の store の削除は BCE か
  先行ガードがある場合に限る。

## 5. Agent C: `loop-bce` と `unroll`

- **スコープ付き範囲事実** (`internal/ssa_pass/loop_range.mbt`): 基底 `RangeAnalysis` を書き換えず、
  地点固有の上書き事実と変数間上限関係 `UpperRelation` を持つ `ScopedFacts` を提供する。
  `If` の真偽・`br_if` の継続経路で signed/unsigned を分けて絞り、兄弟・合流・次反復へ漏らさない。
  例: `x <u 10` 真で `x ∈ [0,9]`、偽で `x.umin >= 10`。`x <s 10` 真は `smax <= 9` だが
  unsigned 上限は変えない。
- **軽量 SCEV + `loop-bce`**: ラベル付きで単一 backedge、先頭に前判定 `br_if exit` ガード、
  誘導変数 `phi = phi + step`（正の 2 乗定数）、`start >= 0`、本体が直線のループを対象にする。
  ガード条件から継続経路の `i <s/u bound` 関係を検証し、最終反復値
  `last = start + ((bound - 1 - start) /u step) * step` と各アクセスのアフィン式
  `base + (phi << k) + c + memarg.offset` について、入口ガードでオーバーフローと
  `<= mem.byte_len - width` を確認する。fast 版は対象アクセスを unchecked にし、slow 版は
  従来の checked 経路をそのまま実行する（事前 trap なし・先行 store 後の trap 順序保存）。
  call / call_indirect / grow / atomic / 共有メモリ / 複雑な制御 / 非不変 loop param を base に
  するアドレス / 非アフィンアクセス / 負の memarg.offset は拒否する。既存 `bce` が静的に
  unchecked にしたアクセスは二重ガードしない。統計 `loop-bce` は versioning で被覆したアクセス数、
  共有メモリ時は simplify 側も `shared-memory` で拒否し lower と一致する。
- **`unroll`**: 単一 backedge・先頭ガード・直線本体のループ本体を lower 時に 1x/2x/4x 複製する。
  各複製は状態 local slot（および値 param の `lp_` slot）を読み直し、途中複製は backedge の
  `continue` を省いて次の複製へ落ちる。各複製先頭の既存ガードが `break` するため、余り反復は
  追加ループなしで処理される（0/1/2/3/5/7/9 回で検証）。再結合・並べ替え・演算融合はしない。
  自動倍率は本体 op 数 <=16 かつ live 値数 <=12 なら 4x、<=40 かつ <=24 なら 2x、それ以外 1x。
  `body_ops * factor <= 64`。`plan_loop_unroll(f, enable, max_factor)` で 1/2/4 を明示比較可能。
  ON/OFF の 1x は生成コード完全同一。値結果を持つ Yield 型ループは対象外。
- 制限: 後判定ループ（`br_if loop` バックエッジ型）は未対応。`loop-bce` は前判定・直線本体・
  アフィンアドレスのみで、入れ子ループの不変式アドレスや call を含む本体は拒否。端数処理は
  追加ループではなく既存ガードによる途中脱出。CLI から倍率直接指定はなく API で比較する。
  展開単独ではループ内検査数は変わらず、`bce` 併用時は inline 検査がコピー数だけ増える。

## 6. 検証と計測

- 単体・whitebox: `internal/ssa_pass/*_wbtest.mbt`（各パスの ON/OFF・拒否理由・境界）と
  `internal/moon_backend/*_wbtest.mbt`（lower の生成コード差分）、ルート `demand_wbtest.mbt`。
- 全ターゲット: `moon check --deny-warn`、`moon test --target native`、`moon test --target js`。
- 差分検証: `tools/perf_compare/run.mjs` に `--extra` / `--label` を追加し、
  `tools/phase19/bench_configs.mjs` が REF（既定 15 規則）・各単独・全 ON・各系統を外した
  組み合わせを同一入力・同一 release 条件で実行する。各候補は元 Wasm の V8 実行と
  戻り値・checksum を比較し、不一致なら harness が失敗する。
- 計測結果と生データは `.local/phase19/perf/summary.tsv`（ローカル成果物、コミットしない）に保存。
  実行コマンド:
  ```sh
  node tools/phase19/bench_configs.mjs --suite all --target wasm \
    --sets 3 --warmup 15 --iters 30 --out-dir .local/phase19/perf
  ```
  測定は 1 ホスト・Node/Wasm ターゲットのみ（この作業環境は macOS arm64）。DuckDB・unkernel の
  実アプリ計測、Native/Wasm-GC の性能、RSS・ビルド時間の本格比較は未実施または参考値に留まる。

## 7. 計測結果（2026-12-23、macOS arm64 / Node v26.15.1 / wasm target）

条件: 同一ホスト、`--no-baseline --suite all --target wasm --sets 3 --warmup 15 --iters 30`、
各設定 90 サンプル。REF は既定 15 規則、各単独・全 ON は REF に実験規則を追加したもの。
生データは `.local/phase19/perf/{summary.json,summary.tsv,*.json}`（コミット対象外）。

### K1〜K4 の中央値（ms）と REF 比（カッコ内）

| 設定 | K1 i32x4.sum | K2 f32x4.axpy | K3 i32x4.dot | K4 v128.copy |
|---|---:|---:|---:|---:|
| REF | 0.093 | 0.130 | 0.094 | 0.023 |
| `demand` | 0.093 (1.00x) | 0.131 (1.01x) | 0.167 (1.77x) | 0.023 (1.00x) |
| `alias-mem` | 0.037 (0.40x) | 0.271 (2.09x) | 0.107 (1.14x) | 0.023 (0.99x) |
| `stack-sroa` | 0.036 (0.39x) | 0.129 (0.99x) | 0.167 (1.77x) | 0.023 (0.99x) |
| `loop-bce` | 0.104 (1.12x) | 0.123 (0.95x) | 0.171 (1.81x) | 0.024 (1.03x) |
| `unroll` | 0.048 (0.52x) | 0.119 (0.92x) | 0.115 (1.22x) | 0.022 (0.96x) |
| 全 ON | 0.092 (0.99x) | 0.101 (0.78x) | 0.167 (1.77x) | 0.023 (1.00x) |

- `demand` / `alias-mem` / `stack-sroa` は K1〜K4 の生成コード・バイト数が REF と同一で、
  上記の変動は同一コードに対する測定ノイズ（例: `demand` の K3 1.77x）。5% 超の再現性ある
  改善・退行とは扱わない。
- `loop-bce` / `unroll` / 全 ON は K1〜K4 で実際に生成コードが変わる（サイズ増）が、
  実行時間の中央値は設定・カーネルによって上下し、同一ホストでもサブ 0.2ms の測定は
  ばらつきが大きい。この 1 回の受理 run だけでは再現性のある 5% 超改善を確認できない。
- 元 Wasm（V8）比では REF が K1 4.66x / K2 4.05x / K3 4.60x / K4 1.07x、全 ON が
  K1 4.65x / K2 3.24x / K3 8.39x / K4 1.09x。JS SIMD の 50x 以内・Native/Wasm の 1.05x 以内という
  挑戦目標は、この環境・wasm ターゲットだけでは判定できない（JS は未計測、K1〜K4 は目標未達）。
- core4（arith / branch / memory / call）は実験規則が適用されず、生成バイト数は REF と同一
  （3870 / 3902 / 4032 / 4013 bytes）。実行時間もノイズ範囲。

### 生成サイズ（K1〜K4、生成 wasm の raw bytes）

| 設定 | K1 | K2 | K3 | K4 |
|---|---:|---:|---:|---:|
| REF | 4918 | 5452 | 5348 | 4804 |
| `loop-bce` | 5529 | 6923 | 6306 | 5708 |
| `unroll` | 5669 | 6182 | 5835 | 6292 |
| 全 ON | 6686 | 8104 | 7097 | 8101 |

生成 `.mbt` 合計は全 ON で REF 比 K1 +15.8% / K2 +22.1% / K3 +14.8% / K4 +27.5%、
core4 は +0.0%。`loop-bce` の versioning と `unroll` の複製がそのままコード増になっている。
したがって Phase 19 の全候補は **既定 OFF の実験フラグのまま** とし、既定 ON 化はしない。
ビルド時間・最大 RSS・変換時間の本格比較は未実施（harness は記録するが、今回の受理 run では
計測ノイズとビルドキャッシュの影響が大きく、判断材料にしていない）。

### 差分検証（8 通り）

`tools/perf_compare/run.mjs --no-baseline --suite all --target wasm --sets 1 --warmup 1 --iters 2`
を REF・`demand`・`alias-mem`・`stack-sroa`・`loop-bce`・`unroll`・全 ON・A 抜き・B 抜き・C 抜きの
10 設定で実行し、全 8 workload（core4 + K1〜K4）で元 Wasm の V8 実行と戻り値・checksum が一致した
（不一致・harness 失敗 0）。各最適化の境界・拒否例は whitebox テストで別途固定している。
