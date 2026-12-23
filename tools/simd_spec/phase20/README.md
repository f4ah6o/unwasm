# Phase 20 SIMD edge-case differential suite

V8 (Node) を oracle にして、SIMD の境界値・部分 lane demand・メモリ意味論を
JS / Native / Wasm / Wasm-GC で差分検証するための補助ツール群。

## 内容

| ファイル | 内容 |
|---|---|
| `gen_phase20_edge_cases.py` | `phase20_*.wast` と `trap_state_actions.json` を V8 oracle から生成 |
| `phase20_f32.wast` / `phase20_f64.wast` | f32x4/f64x2 演算・NaN・符号付きゼロ・subnormal・infinity・丸め・splat/replace/比較 |
| `phase20_conv.wast` | saturating conversion・convert・promote/demote |
| `phase20_i32.wast` / `phase20_i64.wast` / `phase20_small_int.wast` | 整数演算・比較 mask・シフト・bitmask/all_true/any_true・shuffle/swizzle・bitselect |
| `phase20_cross.wast` | F32/F64/I32/I64 の cross-representation 連鎖・select |
| `phase20_memory.wast` | v128.load の 16byte 境界、未使用 lane OOB、select/if/loop、trap 順序、memory.grow 後アクセス |
| `run_trap_state_diff.mjs` | trap 後のメモリ状態を V8 と生成 JS パッケージで比較（spec_runner では観測できない） |
| `const_kernel.wat` / `bench_const.mjs` | ループ内 `v128.const` の BigInt 生成有無を測る microbenchmark |

各関数は 1 lane だけを `extract_lane` して返すものが多く、部分 lane demand の
codegen を直接通す。NaN は `nan:arithmetic` を許容結果集合として扱い、
ビット保存が必須の abs/neg/pmin/pmax/reinterpret は整数ビットで完全一致を要求する。

## 再現

```sh
export PATH="$HOME/.moon/bin:$PATH"
python3 tools/simd_spec/phase20/gen_phase20_edge_cases.py

# wast2json (wabt) で JSON 化
rm -rf .local/phase20-c/simd_spec/edge_json
for f in tools/simd_spec/phase20/phase20_*.wast; do
  n=$(basename "$f" .wast)
  mkdir -p ".local/phase20-c/simd_spec/edge_json/$n"
  wast2json "$f" -o ".local/phase20-c/simd_spec/edge_json/$n/$n.json"
done

# JS / Native（spec_runner はこの 2 target を公式サポート）
for t in js native; do
  moon run --target native tools/spec_runner -- \
    --spec-json-dir "$PWD/.local/phase20-c/simd_spec/edge_json" \
    --target "$t" --batch-size 16
done

# trap 後のメモリ状態（JS 生成パッケージ vs V8）
node tools/simd_spec/phase20/run_trap_state_diff.mjs

# ループ内 v128.const の microbenchmark（before/after）
node tools/simd_spec/phase20/bench_const.mjs --label after \
  --out .local/phase20-c/perf/const_after.json
```

### Wasm / Wasm-GC での実行（一時緩和が必要）

`tools/spec_runner/main.mbt` の `--target` 検証は `js|native|both` のみ許可する。
Wasm / Wasm-GC で検証する場合は次の 1 行を一時的に緩和して実行し、**検証後に元へ戻す**
（恒久変更は入れていない）:

```diff
-      if target != "js" && target != "native" && target != "both" {
+      if target != "js" && target != "native" && target != "both" && target != "wasm" && target != "wasm-gc" {
```

## 既知の JS-only 差分（未修正）

`f32` の signaling NaN payload は MoonBit JS の `Float`（JS Number）境界で
quiet 化される。typed Float lane を使う f32x4 codegen（`f32x4.abs`/`neg` の
sNaN 定数・ロード、`f32x4.splat(sNaN)`、`f32x4.replace_lane(sNaN)`）は JS で
payload を保持できず、Native / Wasm / Wasm-GC は完全一致する。
詳細は `docs/ssa/phase20-simd.md` を参照。
