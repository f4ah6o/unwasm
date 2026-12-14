# wasm2moon SIMD 追加要件: 基準値と再測定手順（S0）

- 目的: SIMD 実装（S1–S8）で「既存回帰なし」を判定するための基準を固定する。
- 基準ツリー: `feat/simd` / base **`c7585c2`**（Phase 4 マージ後の main）。
- 旧 base `99918fc`（Phase 3 マージ後）の値は §2.2 に **historical** として残す。
- 作成日: 2026-12-14（Asia/Tokyo）
- 環境: Linux x86_64 / Node.js `v26.15.0` / wabt `1.0.42` / WebAssembly spec tag `wg-2.0`
  （`fffc6e12fa454e475455a7b58d3b5dc343980c10`）
- **注意**: §2.0 は S0 時点の PR base（`c7585c2`）で実測した値。§2.1/§2.2 は過去の基準（historical）であり、
  「現在の実測」と混同しないこと。性能値は Phase 0 の既往基準で、SIMD 専用ベンチマークは S7/S8 で作る。

## 1. CI の現状（`.github/workflows/stable_check.yml`）

| ジョブ | 実行環境 | 主なステップ |
|---|---|---|
| `check` | ubuntu-latest / macos-latest / windows-latest | MoonBit toolchain 導入、`moon prove`（Linux、12 goals ratchet）、`moon version --all`、`moon update`、`moon check --deny-warn`、`moon fmt` + `git diff --exit-code`、`moon test --target all`、`moon test --target all --release`、`tools/ssa_e2e`（Linux）、CLI exit-code matrix（Linux）、`tools/eval_order_regression`（Linux）、`tools/roundtrip` smoke + wasm5 + replay + shrink（Linux） |
| `spec-conformance` | ubuntu-latest | wabt `1.0.42` と spec tag `wg-2.0` の `test/core` を取得し、`CORE_SPEC_FILTER` の 25 語だけを wast2json → `tools/spec_runner --target both --batch-size 16 --fail-on-target-diff --baseline tools/spec_runner/core_baseline.json`。続けて memory/data の external-data split（`--external-data-threshold 0`） |

`CORE_SPEC_FILTER`（現状、SIMD を含まない）:

```text
i32,i64,conversions,memory,memory_copy,memory_fill,memory_grow,memory_size,data,block,loop,if,br,br_if,br_table,call,call_indirect,select,local_get,local_set,global,table_copy,table_grow,table_size,return_call
```

- **SIMD は CI で 1 件も実行されていない**: filter に `simd` が無く、`moon test` にも SIMD テストが無い。
  この状態を「SIMD の基準が 0 件」と記録する。
- S6 では既存 filter / ratchet / 必須チェックを弱めず、SIMD 専用ジョブ（例: `simd-conformance`）を
  追加する。`test/core/simd` の 58 ファイル、`assert_return` 24,281 / `assert_trap` 54 /
  `assert_invalid` 669 / `assert_malformed` 510（`docs/simd/inventory.md` §4.3）。
- MoonBit ツールチェーンの版は CI で固定されていない（`setup-moonbit` の既定、Windows は `latest`）。
  V128 / `core/simd` は実験的 API のため、S1 以降で CI の版固定を追加する必要がある。

## 2. テスト基準

### 2.0 Phase 4 base 基準（`c7585c2`、S0 時点の現行 main）

| 対象 | コマンド | 実測値 |
|---|---|---|
| 単体（debug/release） | `moon test --target all` / `--release` | native 441/441、js/wasm/wasm-gc 423/423 |
| SSA 内部 | `moon test internal/ssa --target all` | 196/196 |
| root SSA | `moon test . -f 'ssa:*' --target all` | 78/78 |
| e2e | `moon run --target native tools/ssa_e2e -- --oracle engine --self-check` | 42 cases / 40 fixtures / 290 cells / self-check 136 |
| 評価順 | `tools/eval_order_regression` | 144/144 |
| roundtrip | `tools/roundtrip --suite smoke`（engine+wasm5） | 4140/4140 |
| check/fmt | `moon check --deny-warn` / `moon fmt && git diff --exit-code` | 0 / 差分なし |

SIMD は Phase 4 base でも **0 件**（CI filter に `simd` が無い・テスト無し）。この 0 件が S1 以降の回帰基準。

### 2.1 Phase 0 基準（historical、`3f5622b`、`docs/ssa/baseline.md` から引用）

| 対象 | コマンド | 実測値 |
|---|---|---|
| 単体（debug） | `moon test --target all` | native 54/54、js 36/36、wasm 36/36、wasm-gc 36/36 |
| 単体（release） | `moon test --target all --release` | 同上 |
| 評価順・trap 回帰 | `moon run --target native tools/eval_order_regression` | 144/144（16 case × 3 modes × 3 targets） |
| roundtrip smoke（engine + wasm5） | `moon run --target native tools/roundtrip -- --suite smoke --targets js,native,wasm --modes off,prior,recover --oracle engine,wasm5` | 4140/4140 セル、mismatch/build_err/harness_err/unsupported/skip 0、oracle disagreement 0 |
| spec ratchet（js + native） | `moon run tools/spec_runner -- --target both --filter <25 語> --batch-size 16 --fail-on-target-diff --baseline tools/spec_runner/core_baseline.json` | 137 modules（23 skip、114 runnable）、assert_return 6843/6843、assert_trap 606/606、OVERALL 7449/7449、0 regressions |
| external data split | `--external-data-threshold 0` | 5 modules、53/53、divergence 0 |

### 2.2 Phase 3 基準（historical、`99918fc`、統合実測から引用）

| 対象 | 実測値 |
|---|---|
| `moon test --target all` | native 371 / 他 353 |
| 評価順 | 144/144 |
| roundtrip smoke | 4140/4140 |
| `tools/ssa_e2e` | 32 cases / 189 cells / self-check 63 |

Phase 1 の記録（`.local/coordination/phase1-pr.md`）では native 179 / 他 161、Phase 2 では native 253。
テスト数は各 Phase で増えるため、**SIMD PR では「base の実測値」を PR ごとに再取得**し、
`docs/ssa/baseline.md` の Phase 0 値と比較しない（比較対象を base SHA とする）。

## 3. 性能基準（core4、Phase 0 実測）

出典: `docs/ssa/baseline.md` §2（base = current = `3f5622b` の control run、2 回反復、
Node v26.15.0、15 warmup + 30 measured calls × 3 sets、CPU pin 4、Latin-square 順序）。
ノイズ床: steady 比 ±1.2%、startup ±5%、生成ビルド ±6%、サイズ 0%。

### 3.1 JS 定常実行（wasm ターゲット）

| workload | n | original 中央値 (ms) | base/original | current/original | 判定 |
|---|---:|---:|---:|---:|---|
| arith | 12,254,902 | 10.694 | 1.0019 | 1.0068 | PASS |
| branch | 42,683,057 | 11.870 | 0.9466 | 0.9492 | PASS |
| call | 11,762,215 | 9.960 | 0.9962 | 0.9999 | PASS |
| memory | 47,202,096 | 9.937 | 0.9927 | 0.9861 | PASS |

目標は元 Wasm 比 1.05 以下（マスタープロンプト §7）。SIMD 追加後も同じ core4 で
「元 Wasm 比」と「base/current」を測る。**SIMD の速さを core4 の数値で代用しない**
（core4 は SIMD を使わない。S7/S8 で SIMD 専用 workload を追加する）。

### 3.2 起動・サイズ・変換（Phase 0、参考）

- 起動: 生成モジュールは original の約 10 倍（0.26–0.29 ms vs 0.023–0.028 ms）。
  `@boot.Module::new()` の初期化が支配的。startup は base/current 比較を主とする。
- サイズ: core4 で base と current が同一（`.mbt` 40,635–40,856 B / 11 files / 3 packages、
  生成 wasm 3,883–4,137 B、比 1.0000）。
- 変換時間・生成パッケージビルド・ピーク RSS: control run の current/base は
  wall 0.778–1.087（変換、プロセス起動込み 3.3–5.3 ms）、ビルド 0.963–1.057（65–72 ms）、
  ピーク RSS 2.27–2.43 MiB / 29.0–29.3 MiB。ノイズとして扱う。

### 3.3 SIMD 性能の現状（S0 の予備観測）

- 参照系: Node.js `v26.15.0` の `WebAssembly` が `v128.const` + `i32x4.extract_lane` を
  実行できることを S0 プローブで確認した（`node_simd_oracle.wasm` → `f() = 42`）。
  S6 の差分オラクルは Node を第 1 候補とする。
- MoonBit native: `i32x4_add` は `paddd %xmm1,%xmm0` の 1 命令に lower された（S0 プローブ）。
  一方 `v128_xor` は 2×64bit `xor`、`v128_load`/`store` はバイト単位ヘルパ呼び出しになっており、
  **全命令が 1 ハードウェア命令になるわけではない**。S7 で命令別に確認する。
- MoonBit wasm backend: `v128.const` / `i32x4.add` / `v128.store` / `v128.any_true` などを
  実際の Wasm SIMD として出力する（S0 プローブ、`wasm2wat` で確認）。
- MoonBit js backend: `V128` は BigInt によるエミュレーション。SIMD の速度向上は期待できない。
- したがって S8 の性能評価は **native と wasm を主、js を参考**とし、backend 別に報告する。
  未測定を「高速化達成」と書かない。

## 4. 再測定コマンド

```bash
export PATH="$HOME/.moon/bin:$PATH"
# 単体（base の実測値を PR ごとに取得）
moon test --target all
moon test --target all --release
# 評価順
moon run --target native tools/eval_order_regression
# roundtrip（oracle はビルド済み wasm5 を明示）
W2M_WASM5_ORACLE="${ORACLE_PATH:?}" \
moon run --target native tools/roundtrip -- \
  --suite smoke --targets js,native,wasm --modes off,prior,recover \
  --oracle engine,wasm5 --out "${RESULTS_DIR:?}"
# spec ratchet（CI と同じ。CORE_SPEC_FILTER は stable_check.yml を正とする）
moon run tools/spec_runner -- \
  --spec-json-dir /tmp/spec_json --target both \
  --filter "$CORE_SPEC_FILTER" --batch-size 16 \
  --fail-on-target-diff --baseline tools/spec_runner/core_baseline.json
```

- 性能 harness は Phase 0 時点ではローカル実装（`.local/baseline/perf/`）で、リポジトリ内への
  移設は Phase 12 で判断する。`tools/perf_compare/run.mjs` は 4 負荷の簡易比較用。
- S7/S8 の SIMD ベンチは、同一マシン・同一ランタイム・同一入力・release 条件で
  「強制 scalar」と「native SIMD」を比較し、10 回以上・中央値・ばらつき・倍率を記録する。
  未対応・未検証を明示する。

## 5. 既知の制約・注意

1. `docs/ssa/baseline.md` の数値は Phase 0（`3f5622b`）のもので、`99918fc` の再測定ではない。
   S0 では再測定せず、引用元を明示するに留めた。
2. Phase 3 のテスト数（native 371 等）はローカル記録 `.local/coordination/STATUS.md` の値で、
   CI の実測ログそのものではない。SIMD PR では CI の実測を正とする。
3. 既存 CI の `spec-conformance` は `simd` を実行しない。SIMD の「合格」を既存 ratchet の
   数値で代用しない。
4. 仕様テストの `assert_invalid` / `assert_malformed` は validation 層を必要とする。
   現行 decoder は構文解析のみ（`docs/ssa/inventory.md` Q16）であり、S6 の合格範囲を
   別途定義する必要がある。
5. CI の MoonBit toolchain は未固定。V128 / `core/simd` の実験的 API に依存する S1 以降は、
   版固定なしの「最新で通った」を合格根拠にしない。
