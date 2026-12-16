# 公式コンパイラ往復検証・SSA 簡約規則 (`docs/roundtrip/rules.md`)

## 1. 概要

`tools/roundtrip` は公式 `moonc` (`moon build --target wasm --release`) が生成した Core Wasm モジュールを丸ごと `decode -> transpile`（Phase 14 以降は strict SSA 固定）し、生成された Pure MoonBit プロジェクトを `js` / `native` / `wasm` の 3 ターゲットへ再コンパイルして実行し、元の Wasm の直接実行結果と型タグ付き固定幅 16 進ビット列で照合する。

`tools/eval_order_regression` は Wasm の評価順序・trap 保存・`local.tee` 健全性の最小反例（16 ケース × `ssa` × `js`/`native`/`wasm` = 48 セル）を release ビルドで実実行検証する。

## 2. SSA 簡約規則（Phase 14 以降）

Phase 14 で Legacy recovery 経路（旧 `enable_recover` / R01–R05 / `RecoverExpr` / `StackMeta` / `--no-recover` / `--recover`）は撤去した。現在の式復元・簡約は strict SSA の `SsaOptions.simplify`（既定全 15 規則、`none` で全 OFF）と `internal/ssa_pass` の独立パスで行う。詳細な適用条件・反例・不適用理由は `docs/ssa/design.md` §10・§12.29〜§12.31 と `docs/ssa/perf.md` を正とする。

| 規則キー | 内容（概要） |
|---|---|
| `r01` | `i32.wrap_i64` 後のゼロ拡張 i32 パターンの `i64.popcnt` 簡約（`clz`/`ctz` は新規 op を作らない契約のため非対象） |
| `r02` | `i32.wrap_i64(i64.extend_i32_s/u(x))` → `x` |
| `r03` | `eqz(cmp)` 双対 / `eqz(xor(x, const))` / 二重補元（`xor(xor(x,-1),-1)`）等のパターン簡約（単発 `xor(x,-1)` は変換しない） |
| `r04` | ゼロマスク定数シフトの削除と、非ゼロ定数シフトの拒否（`r04:nonzero-constant-shift`） |
| `r05` | `i64.extend_i32_u(i32.wrap_i64(x))` の上位 32bit ゼロ証明による簡約 |
| `constprop` / `cse` / `dce` / `range` | 定数伝播・共通部分式除去・死値除去・範囲解析 |
| `load-fwd` / `store-elim` / `licm` | load 転送・冗長 store 除去（ループ末尾化を含む）・不変式 hoist |
| `addr` / `bce` | アドレス簡約・境界検査除去（非 trap 証明時） |
| `expr` | 単一使用の純粋・非 trap 式を定義位置から使用位置へ畳む式復元（状態/メモリ/atomic 等は不適用） |

### 評価順序・trap 保存の不変条件

- すべての簡約は SSA の定義・支配・評価順序を保存し、`expr` は純粋・非 trap 式のみを移動する（`expr` の不適用理由は `TranspileStats.ssa_simplify_rejected` で観測できる）。
- `select`・分岐引数・`local.set/tee`・`global.set`・`drop` における trap / 副作用順序は SSA IR の op 順と lower が保存する。
- メモリ最適化（`addr` / `bce` / `load-fwd` / `store-elim`）はメモリ効果・trap 保存の条件を満たす場合のみ適用し、不適用理由を記録する（`docs/ssa/memory-effects.md`）。
- 旧 Legacy の `ValFact` / `StackMeta` / `checked_end` 支配的 BCE は撤去済み。同等の安全性は SSA の範囲解析・メモリ効果モデル・e2e / spec 検証で担保する。

## 3. メモリ読み出し実装メモ

`Memory::load_i16_u_unchecked` / `load_i32_unchecked` / `load_i64_unchecked` は `FixedArray[Byte]::unsafe_get` による直接バイト読み出し＋シフトを使用している。性能差は対象モジュール・ターゲット・リリース設定ごとに実測すること。

## 4. 再現コマンド

```bash
# 評価順序・trap・local.tee 回帰（16 ケース × 1 モード × 3 ターゲット = 48 セル）
moon run tools/eval_order_regression --target native

# 独立 wasm5 オラクル（moonbitlang/wasm5@0.1.1 / 1be897d9 固定、製品依存から分離）のビルド
RUN_DIR="$(mktemp -d)"
bash tools/wasm5_oracle/build.sh "$RUN_DIR/wasm5_oracle.exe"
export W2M_WASM5_ORACLE="$RUN_DIR/wasm5_oracle.exe"

# moonc 往復検証（smoke: 基本 12 関数 + 16 ユニーク式木 × 16 入力 + 手書き 12 ケース、1 モード × 3 ターゲット = 1,380 セル）
moon run tools/roundtrip --target native -- --suite smoke --targets js,native,wasm --oracle engine,wasm5 --out "$RUN_DIR/smoke"

# 保存ケースの独立再実行（SHA-256 検証・オラクル再実行・変換/再ビルド/再実行）
moon run tools/roundtrip --target native -- --replay "$RUN_DIR/smoke/sample_case.json" --out "$RUN_DIR/replay"

# CLI 負例・wasm5 単独/利用不能検証・条件付き 1bit 故障縮小と前後 replay
bash tools/roundtrip/verify_cli_negative_and_shrink.sh "$RUN_DIR/smoke"

# full スイート（基本 12 関数 + 128 ユニーク式木 × 16 入力 + 手書き 12 ケース、1 モード × 3 ターゲット）
moon run tools/roundtrip --target native -- --suite full --targets js,native,wasm --oracle engine,wasm5 --out "$RUN_DIR/full"
```

Phase 14 で `tools/roundtrip` の `--modes` は撤去され、mode は `ssa` 固定になった。保存ケース JSON の `modes` も `["ssa"]` を記録・検証する。
