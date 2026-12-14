# tools/ssa_e2e — Structured SSA Phase 1/2a/3 の e2e 差分テスト

`docs/ssa/fixtures.md` §7 の E01-E16（Phase 1/2a）と E17-E24（Phase 3: 構造化制御）を
実行する（E25 は Phase 3 の追加ケース: 状態 join）。手書きの最小 Wasm を `decode` → strict SSA（または Phase 2 ゲーティングの
非 strict フォールバック）で transpile し、生成パッケージを実際に native release
ビルド・実行して、期待値と Node engine オラクルの両方に一致することを確認する。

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
PASS E25 (6/6 cells): strict mutable-local state joins across if (7 * 3 = 21)
self_check: 55/55 tampered cases detected
ssa_e2e: cases=28 fixtures=27 passed=28 failed=0 cells=165/165
```

失敗時は `FAIL <ID>: <title>` とセル名（expected/actual 付き）を出す。

### 実測（2026-12-14, Linux, moon 0.1.20261207）

- Phase 2a 時点: `cases=17 fixtures=16 passed=17 failed=0 cells=99/99`、`self_check=33/33`。
- Phase 3 時点: `cases=28 fixtures=27 passed=28 failed=0 cells=165/165`、`self_check=55/55`。
- Phase 3 の内訳: E01-E16（Phase 1/2a、E10 は 2 変種）+ E17-E24（Phase 3 構造化制御）
  + E25-E27（Phase 3 追加: 状態 join、関数ラベルへの br_if / br_table）。
  exec ケース 27 件 × 6 セル + strict 拒否 1 件 × 3 セル = 165 セル。
- work root を空にしてからの実行（生成パッケージの native release ビルド 25 回を含む）で約 11.8 秒。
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
| E10-strict | B06: `i32.rem_s` | strict | `TranspileError`（`strict SSA` + `i32.rem_s@2`）、生成物なし |
| E10-fallback | B06: `i32.rem_s` | fallback | `OK:i32:0x00000001`、理由 `i32.rem_s@2` |
| E11 | A13: `local.set`/`local.get` | strict SSA | `OK:i32:0x0000002a` |
| E12 | A14: `local.tee` | strict SSA | `OK:i32:0x0000002a`（2 * 21） |
| E13 | A15: `select` | strict SSA | `OK:i32:0x00000007` |
| E14 | A17: `i32.div_s`（負値） | strict SSA | `OK:i32:0xfffffffd`（-7 / 2） |
| E15 | A17: ゼロ除算 | strict SSA | exit≠0、`trap:divide_by_zero` |
| E16 | A18: `i64.div_s`（負値） | strict SSA | `OK:i64:0xfffffffffffffffd` |
| E17 | 値を返す `if` | strict SSA | `OK:i32:0x0000000a`（c=1, a=5, b=7） |
| E18 | `block` 脱出（`br 0`） | strict SSA | `OK:i32:0x0000002a`（41 + 1） |
| E19 | `loop` の運搬引数 + `br_if` continue | strict SSA | `OK:i32:0x00000008`（5 + 2 + 1） |
| E20 | `br_table` dispatch（default） | strict SSA | `OK:i32:0x0000006b`（7 + 100） |
| E21 | `block` 内の `if` 入れ子 | strict SSA | `OK:i32:0x0000000f`（5 * 3） |
| E22 | 多値ブロック（`TypeIdx` ブロック型） | strict SSA | `OK:i32:0x0000002a`（20 + 22） |
| E23 | `if` 内の早期 return + 到達不能 | strict SSA | `OK:i32:0x00000006`（5 + 1） |
| E24 | `if` 内の unreachable | strict SSA | exit≠0、`trap:unreachable` |
| E25 | 可変 local の state join（if 両枝） | strict SSA | `OK:i32:0x00000015`（c=0, b=7） |
| E26 | 関数ラベルへの `br_if`（条件付き return） | strict SSA | `OK:i32:0x00000005`（c=1, x=5） |
| E27 | `br_table` の関数ラベル / block ラベル混在 | strict SSA | `OK:i32:0x00000005`（sel=0, x=5） |

- E04/E05 は design §12 / §15-15 で `i64.const` が Phase 2/4 送りのため、
  非 strict フォールバック（Legacy 生成）の native 実行とオラクル一致で
  意味論・ビット保持を固定する。Phase 2 で strict 版に切り替える。
- E10 は 1 fixture・2 変種（strict 拒否と非 strict フォールバック）。
  サマリの `cases` と `fixtures` が 1 だけずれるのはこのため（E10 のみ 2 変種）。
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
- 関数の結果は 0/1 値のみ（runner/オラクルの `OK:` 形式は関数結果の多値に未対応。
  関数結果 >1 は root 適格性で `multi-value-result` として Legacy へ回す）。
  関数内ブロックの多値（E22 の `block (result i32 i32)`）は SSA で lower するため
  対象内。f32/f64/参照型は適格性外のため E 系では使わない。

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
