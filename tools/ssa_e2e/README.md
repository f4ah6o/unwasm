# tools/ssa_e2e — Structured SSA Phase 1 の e2e 差分テスト

`docs/ssa/fixtures.md` §7 の E01-E10 を実行する。手書きの最小 Wasm を
`decode` → strict SSA（または Phase 2 ゲーティングの非 strict フォールバック）
で transpile し、生成パッケージを実際に native release ビルド・実行して、
期待値と Node engine オラクルの両方に一致することを確認する。

## 実行

```bash
export PATH="$HOME/.moon/bin:$PATH"
moon run --target native tools/ssa_e2e -- --oracle engine
```

オプション:

| オプション | 既定 | 意味 |
|---|---|---|
| `--oracle <engine>` | `engine` | 参照オラクル。Phase 1 は Node 標準 WebAssembly API の `engine` のみ（`wasm5` は Phase 2 の拡張） |
| `--self-check` | off | 比較器の有効性検査。期待値 1 ビット改ざんで runner 値比較が不一致になること、runner 出力改ざんでオラクル比較が不一致になること、strict 拒否ケースの期待エラー改ざんを検出できることを確認する（design §11.5） |
| `--work-root <dir>` | `.local/ssa_e2e` | 生成パッケージと作業ファイルの置き場。環境変数 `W2M_SSA_E2E_WORK` でも指定可。workspace 配下を使うこと |
| `-h`, `--help` | | 使い方表示 |

終了コード: `0` = 全ケース成功、`1` = 失敗（セル不一致・self-check 未検出を含む）、`2` = 引数エラー。

出力（決定論的。乱数・時刻・並列実行なし）:

```
PASS E01 (6/6 cells): strict add (5 + 7 = 12)
...
self_check: 21/21 tampered cases detected
ssa_e2e: cases=11 fixtures=10 passed=11 failed=0 cells=63/63
```

失敗時は `FAIL <ID>: <title>` とセル名（expected/actual 付き）を出す。

### 実測（2026-12-14, Linux, moon 0.1.20261207）

- `cases=11 fixtures=10 passed=11 failed=0 cells=63/63`、`self_check=21/21`。
- work root を空にしてからの実行（生成パッケージの native release ビルド 10 回を含む）で約 4.6 秒。
- 2 回連続実行で stdout が完全一致（決定性確認済み）。
- 終了コード実測: 成功 0、work root 異常時の失敗 1、`--oracle wasm5` の引数エラー 2。
- 作業ディレクトリ名は case ID を小文字化する（例 `E10-strict` → `e10_strict`）。

## ケース（fixtures §7.2）

| ID | Wasm | モード | 期待 |
|---|---|---|---|
| E01 | A03: `i32.add` | strict SSA | `OK:i32:0x0000000c` |
| E02 | A02: `i32.const 42` | strict SSA | `OK:i32:0x0000002a` |
| E03 | A07: `x*5+7` | strict SSA | `OK:i32:0x00000020`（x=5） |
| E04 | A11: `i64.const 5` | fallback（Phase 2 ゲーティング） | `OK:i64:0x0000000000000005` |
| E05 | A12: `i64.const -1` | fallback（同上） | `OK:i64:0xffffffffffffffff` |
| E06 | A06: 0 引数 0 戻り | strict SSA | `OK:void` |
| E07 | A01: identity | strict SSA | `OK:i32:0x0000002a` |
| E08 | A05: 早期 return | strict SSA | `OK:i32:0x00000006` |
| E09 | A08: `unreachable` | strict SSA | exit≠0、`trap:unreachable` |
| E10-strict | B06: `i32.div_s` | strict | `TranspileError`（`strict SSA` + `i32.div_s`）、生成物なし |
| E10-fallback | B06: `i32.div_s` | fallback | `OK:i32:0x00000003`、理由 `i32.div_s@2` |

- E04/E05 は design §12 / §15-15 で `i64.const` が Phase 2/4 送りのため、
  非 strict フォールバック（Legacy 生成）の native 実行とオラクル一致で
  意味論・ビット保持を固定する。Phase 2 で strict 版に切り替える。
- E10 は 1 fixture・2 変種（strict 拒否と非 strict フォールバック）。
  サマリの `cases=11 fixtures=10` はこのため。
- trap ケース E09 は生成 runner が `abort("wasm trap: unreachable")` で
  非ゼロ終了することを確認し、stderr 文言から `trap:unreachable` に分類する。

## 実行契約（fixtures §7.1）

1 ケースにつき 1 生成パッケージ・native のみ・1 回実行。手順:

1. 手書き Wasm（`wasm_fixtures.mbt`、fixtures §1.1 のセクション配列記法）を
   `input.wasm` に書く。
2. Node engine オラクルで元 Wasm を実行し、期待値を独立に取得
   （JSON: `{status, value, host_calls}`。`value` は
   `i32:0x%08x` / `i64:0x%016x` / `void` / `trap:<kind>`）。
3. `transpile_with_ssa(m, cfg, {mode: SsaOn, strict})`。strict ケースは
   `ssa_functions == 対象関数数` かつ `ssa_fallback_functions == 0` を断言。
   fallback ケースは `ssa_functions == 0` かつ理由キーを断言。
4. `out.files`（+ `data_bin`）を生成ディレクトリへ全書き出し。
5. `runner/moon.pkg`（`<mod>/boot` を import）と `runner/main.mbt` を生成。
   runner は `@boot.Module::new()` と export 名呼び出し（`m.f(...)`）だけを使う。
6. `moon build --target native --release runner` を生成ディレクトリ内で実行。
7. `_build/native/release/build/runner/runner.exe` を実行し、stdout の
   `OK:` 行または trap 分類を期待値・オラクルと比較する。

セル（検査単位）:

| セル | 内容 |
|---|---|
| `ssa-stats` | strict の統計断言（関数数・フォールバック数・理由キー） |
| `oracle-expectation` | オラクル結果が静的期待値と一致 |
| `write-package` | 生成パッケージ全ファイル + data.bin の書き出し |
| `runner-build` | native release ビルド成功 |
| `runner-value` | runner 出力が静的期待値と一致 |
| `differential` | runner 出力がオラクルと完全一致（status/value/host_calls） |

strict 拒否ケースは 3 セル（TranspileError 発生・メッセージ照合・生成物なし）。

## オラクル JSON 契約

`tools/roundtrip/oracles.mbt` の `run_node_engine_single` と同じ語彙
（design §15-7 により Phase 1 は局所実装。共有化は Phase 2 の独立 PR）:

```json
{"status":"ok","value":"i32:0x0000002a","host_calls":0}
{"status":"trap","value":"trap:unreachable","host_calls":0}
```

- `i32` は unsigned 32-bit ビット、`i64` は `BigInt.asUintN(64, ...)` の 16 桁 hex。
- trap 分類は `tools/roundtrip` の `classify_mbt_runtime` と同一名。
- ホスト呼び出し `host_calls` は Phase 1 fixture では常に 0。

## 既知の制約

- **Node.js が必要**（`node` が PATH 上にあること）。オラクルは Phase 1 で
  `engine` のみ。
- **POSIX のみ（Linux/macOS）**。Windows は対象外。理由: 依存する
  `tools/sys` は `ffi.c` の POSIX API（`fork`/`exec`/`waitpid`/`mkdir` 等）で
  実装されており Windows 用スタブがない。また Phase 1 PR の CI
  (`stable_check.yml`) は Linux/macOS ランナーのみを対象に step を追加する
  （CI 配線は Root が PR で行う）。
- 生成パッケージのビルドはケースごとに 1 回（合計 10 回）。fixtures §7.1.6 の
  「1 fixture 1 生成パッケージ」を守るため統合しない（E-OPT は Phase 2）。
- work root の既定は cwd 相対 `.local/ssa_e2e`。worktree から実行する場合は
  `--work-root /path/to/wasm2moon/.local/ssa_e2e` のようにリポジトリ外
  共有ディレクトリを指定し、`git status` を汚さないこと。
- Phase 1 は結果 0/1 値のみ（multi-value はオラクル・runner とも対象外）。
  f32/f64/参照型は Phase 1 の適格性外のため E 系では使わない。

## 再現

```bash
cd <repo>   # 例: .worktrees/ssa-impl
export PATH="$HOME/.moon/bin:$PATH"

# e2e（fixtures E）
moon run --target native tools/ssa_e2e --target-dir /path/to/shared/.local/build/differential \
  -- --oracle engine --work-root /path/to/shared/.local/ssa_e2e --self-check

# root の fixture A/B/D と golden
moon test --target native -p f4ah6o/wasm2moon \
  --target-dir /path/to/shared/.local/build/differential
```
