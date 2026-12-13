# 公式コンパイラ往復検証・演算復元規則 (`docs/roundtrip/rules.md`)

## 1. 概要

`tools/roundtrip` は公式 `moonc` (`moon build --target wasm --release`) が生成した Core Wasm モジュールを丸ごと `decode -> transpile` し、生成された Pure MoonBit プロジェクトを `js` / `native` / `wasm` の3ターゲットへ再コンパイルして実行し、元の Wasm の直接実行結果（Node 標準 WebAssembly API）と型タグ付き固定幅16進ビット列で照合する。

## 2. 復元規則一覧

| ID | Wasm 命令列 | 復元する MoonBit 式 | 安全条件・不変条件 | 反例（変換しない） | 既定状態 |
|---|---|---|---|---|---|
| R01 | `i64.clz / ctz / popcnt` → `i32.wrap_i64` | `(x).clz()` / `(x).ctz()` / `(x).popcnt()` (`Int`, 値域 `0..64`) | 単一基本ブロック内で `i64.clz/ctz/popcnt` の直後に `i32.wrap_i64` が続くこと | `wrap` がない場合（結果は `i64`）、`x = 0L` の `clz`/`ctz` は `64` | ON (`enable_recover`) |
| R02 | `i64.extend_i32_s / u` (→ `local.tee`) → `i32.wrap_i64` | 元の `i32` 値 `x` を維持 | `local.tee` 経由時は `x` が書き換え対象ローカルを参照しないこと | 逆順 (`wrap -> extend`)、途中に別演算がある場合 | ON (`enable_recover`) |
| R03 | `i32.const -1` + `i32.xor` / `i64.const -1L` + `i64.xor` | `(x).lnot()` | 定数側が厳密に `-1` (`0xffffffff`) または `-1L` (`0xffffffffffffffff`) であること | `i64.const 0x00000000ffffffffL` との `xor` | ON (`enable_recover`) |
| R04 | `i64.extend_i32_s / u` → `i64.shl / shr_s / shr_u` のシフト量 | `(a << (s & 63))` 等（`to_int64()`/`to_int()` 往復を除去） | シフト量は下位 6bit のみ参照するため符号拡張・ゼロ拡張ともに下位 6bit が同一 | シフト量が別用途にも使われる場合、負のシフト量 `-1`・`63/64/65` で下位 6bit マスクを維持 | ON (`enable_recover`) |
| R05 | `i32.wrap_i64` → `i64.extend_i32_u` | 元の `i64` 値 `orig` へ簡約 | `I64Fact` が上位 32bit ゼロ (`umax <= 0xffffffffUL` または `known_zero` 上位 32bit 全立) を証明できるときのみ | `0x100000000L`、`-1L`、任意入力（棄却して既存のゼロ拡張を維持） | ON (`enable_recover`) |
| IF_EXPR | `if (result T) <pure then> else <pure else> end` | `(if cond { then } else { else })` | 両枝が直線的・副作用なし・分岐なし・trap なし・単一値生成であること | `br/return/unreachable/call/store/div` を含む枝、多値、副作用あり | ON (`enable_recover`) |

## 3. メモリ読み出し再評価（Phase 3）

先行版（PR #16）の `Memory::load_i16_u_unchecked` / `load_i32_unchecked` / `load_i64_unchecked` はすでに `FixedArray[Byte]::unsafe_get` による直接バイト読み出し＋シフトを使用しており、毎回の一時 View 生成は廃止済みである。
`Bytes` へのコピーや非公開 intrinsic は採用せず、先行版の `unsafe_get` 実装を保持した（Bench-A で回帰なし、演算復元と合わせて JS release 約 10% 高速化）。

## 4. 再現コマンド

```bash
RUN_DIR="$(mktemp -d)"
moon run tools/roundtrip --target native -- --suite smoke --targets js,native,wasm --modes off,prior,recover --oracle engine --out "$RUN_DIR/smoke"
moon run tools/roundtrip --target native -- --suite full --targets js,native,wasm --modes off,prior,recover --oracle engine --out "$RUN_DIR/full"
moon run tools/roundtrip --target native -- --replay "$RUN_DIR/smoke/sample_case.json" --out "$RUN_DIR/replay"
```

無効化方法: CLI で `--no-recover`、API で `TranspileConfig { ..TranspileConfig::default(name), enable_recover: false }` を指定する。`--no-opt` は常に `enable_recover` も無効化する。
