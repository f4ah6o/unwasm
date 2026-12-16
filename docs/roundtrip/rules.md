# 公式コンパイラ往復検証・演算復元規則 (`docs/roundtrip/rules.md`)

## 1. 概要

`tools/roundtrip` は公式 `moonc` (`moon build --target wasm --release`) が生成した Core Wasm モジュールを丸ごと `decode -> transpile` し、生成された Pure MoonBit プロジェクトを `js` / `native` / `wasm` の3ターゲットへ再コンパイルして実行し、元の Wasm の直接実行結果と型タグ付き固定幅16進ビット列で照合する。

また、`tools/eval_order_regression` は Wasm の評価順序・trap 保存・`local.tee` / `RecoverExpr` 健全性の最小反例（9モジュール × `off`/`prior`/`recover` × `js`/`native`/`wasm` = 81 セル）を release ビルドで実実行検証する。

## 2. 復元規則一覧と成立条件

| ID | Wasm 命令列 | 復元する MoonBit 式 | 安全条件・不変条件 | 反例（変換しない） | 既定状態 |
|---|---|---|---|---|---|
| R01 | `i64.clz / ctz / popcnt` → `i32.wrap_i64` | `(x).clz()` / `(x).ctz()` / `(x).popcnt()` (`Int`, 値域 `0..64`) | 単一基本ブロック内で直結し、元の `x` が `may_trap` を保持したまま評価されること | `wrap` がない場合（結果は `i64`）、途中に `local.tee` / 実体化 / 状態更新がある場合 | ON (`enable_recover`) |
| R02 | `i64.extend_i32_s / u` → `i32.wrap_i64` | 元の `i32` 値 `x` を維持 | 直接接続のみ。`local.tee` またはスロット実体化時は `RecoverExpr` を破棄し、更新後の global/local 再評価を禁止する | `local.tee` 経由（直後の `global.set` 等で値が変わる反例）、逆順 (`wrap -> extend`) | ON (`enable_recover`) |
| R03 | `i32.const -1` + `i32.xor` / `i64.const -1L` + `i64.xor` | `(x).lnot()` | 定数側が厳密に `-1` / `-1L` であり、かつ定数側の `StackMeta.may_trap == false`（trap や副作用がない）であること | `select(-1, -1, 1 / 0)`、`(-1) \| (1 / 0)`、`i64.const 0x00000000ffffffffL` との `xor` | ON (`enable_recover`) |
| R04 | `i64.extend_i32_s / u` → `i64.shl / shr_s / shr_u` のシフト量 | `(a << (s & 63))` 等（`to_int64()`/`to_int()` 往復を除去） | シフト量は下位 6bit のみ参照するため符号拡張・ゼロ拡張ともに下位 6bit が同一。定数シフト簡約は `!b.may_trap` 時のみ適用 | `select(0, 0, 1 / 0)` や `0 * (1 / 0)` をシフト量とする場合、途中に `local.tee` がある場合 | ON (`enable_recover`) |
| R05 | `i32.wrap_i64` → `i64.extend_i32_u` | 元の `i64` 値 `orig` へ簡約 | `I64Fact` が上位 32bit ゼロ (`umax <= 0xffffffffUL` または `known_zero` 上位 32bit 全立) を証明でき、かつ `local.tee` / 実体化で失効していないこと | `0x100000000L`、`-1L`、任意入力（棄却して既存のゼロ拡張を維持） | ON (`enable_recover`) |
| IF_EXPR | `if (result T) <pure then> else <pure else> end` | `(if cond { then } else { else })` | 両枝が直線的・副作用なし・分岐なし・trap なし・単一値生成であること。条件式が `may_trap` の場合は `if` 式より前に実体化する | `br/return/unreachable/call/store/div` を含む枝、多値、副作用あり | ON (`enable_recover`) |

### 評価順序・trap 保存の不変条件

- `ValFact`（値域・定数証明）と `StackMeta.may_trap`（評価省略・移動可能性）を分離し、1点値域だけで trap し得る式や副作用を省略しない。
- `select` は `v1`、`v2`、条件 `c` を Wasm 評価順に実体化し、非選択候補や条件の trap（OOB・ゼロ除算）および host 呼び出しを保持する。
- `local.set` / `local.tee` / `global.set` / `drop` は、後続の書き込みや trap の前にスタック下位の保留 trap 式を Wasm 順に実体化する。
- `emit_mem_load` の支配的 BCE（`checked_end`）は、先行 load が実際に文として実体化された時点でのみ記録し、未実行の保留式を根拠に後続検査を除去しない。

## 3. メモリ読み出し実装メモ

`Memory::load_i16_u_unchecked` / `load_i32_unchecked` / `load_i64_unchecked` は `FixedArray[Byte]::unsafe_get` による直接バイト読み出し＋シフトを使用している。性能差は対象モジュール・ターゲット・リリース設定ごとに実測すること。

## 4. 再現コマンド

```bash
# 評価順序・trap・local.tee 回帰（9ケース × 3モード × 3ターゲット = 81セル）
moon run tools/eval_order_regression --target native

# 独立 wasm5 オラクル（moonbitlang/wasm5@0.1.1 / 1be897d9 固定、製品依存から分離）のビルド
RUN_DIR="$(mktemp -d)"
bash tools/wasm5_oracle/build.sh "$RUN_DIR/wasm5_oracle.exe"
export W2M_WASM5_ORACLE="$RUN_DIR/wasm5_oracle.exe"

# moonc 往復検証（smoke: 基本12関数 + 16ユニーク式木 × 16入力 + 手書き12ケース = 460入力 × 9セル = 4,140セル）
moon run tools/roundtrip --target native -- --suite smoke --targets js,native,wasm --modes off,prior,recover --oracle engine,wasm5 --out "$RUN_DIR/smoke"

# 保存ケースの独立再実行（SHA-256 検証・オラクル再実行・変換/再ビルド/再実行）
moon run tools/roundtrip --target native -- --replay "$RUN_DIR/smoke/sample_case.json" --out "$RUN_DIR/replay"

# CLI 負例・wasm5 単独/利用不能検証・条件付き 1bit 故障縮小と前後 replay
bash tools/roundtrip/verify_cli_negative_and_shrink.sh "$RUN_DIR/smoke"

# full スイート（基本12関数 + 128ユニーク式木 × 16入力 + 手書き12ケース = 2,252入力 × 9セル = 20,268セル）
moon run tools/roundtrip --target native -- --suite full --targets js,native,wasm --modes off,prior,recover --oracle engine,wasm5 --out "$RUN_DIR/full"
```

無効化方法: CLI で `--no-recover`、API で `TranspileConfig { ..TranspileConfig::default(name), enable_recover: false }` を指定する（いずれも Legacy 経路専用。Phase 13 以降の既定 strict SSA では `enable_recover=false` は明示エラー、CLI は `--ssa=legacy` を併用する）。`--no-opt` は常に `enable_recover` も無効化する。SSA 経路の簡約は `SsaOptions.simplify`（既定全 15 規則）で制御する。
