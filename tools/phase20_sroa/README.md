# tools/phase20_sroa — trap-safe SROA differential harness

固定 seed のランダム Wasm を生成し、**元 Wasm（V8 オラクル）・BASE・candidate** を
同じ入力で実行して、次をすべて比較する差分ハーネスです。

- 戻り値（i32 のビット列）
- trap の有無と trap kind（`out_of_bounds` / `arithmetic` / `unreachable` 等に正規化）
- **trap 後の observable memory**（長さ + FNV-1a 32bit。trap してもホストが観測できる）
- mutable globals（呼び出し後・trap 後）
- imported host function の副作用（呼び出し回数 + 引数和）

`tools/phase20_sroa/` はコンパイラ本体から独立しており、`PassConfig` / CLI /
lowering の配線は行いません。candidate は任意のコンパイラ実行ファイルと追加引数
（例: 将来の SROA 候補や PR #98 の `--ssa-simplify=all,alias-mem`）を指定できます。

## 使い方

```sh
# 10,000 cases（既定 seed 20261223、128 cases/batch、3 inputs/case）
node tools/phase20_sroa/harness.mjs --cases 10000 --seed 20261223 --jobs 8

# 小規模スモーク（BASE と現行 worktree の既定）
node tools/phase20_sroa/harness.mjs --cases 256 --batch-size 128 --jobs 2 --shrink 0

# 既知の危険候補（PR #98 alias-mem）に対する検出感度の確認
node tools/phase20_sroa/harness.mjs --cases 256 --batch-size 64 --jobs 4 \
  --candidate-cli .local/phase20-d/pr98-src/_build/native/release/build/cmd/main/main.exe \
  --candidate-args "--ssa-simplify=all,alias-mem" --shrink 1 --max-shrink-failures 1

# ヘルパの単体テスト
node --test tools/phase20_sroa/harness.test.mjs
```

主なオプション:

| オプション | 既定 | 説明 |
|---|---|---|
| `--seed` | `20261223` | 固定 seed（u32）。case id と混ぜて per-case seed を作る |
| `--cases` | `10000` | 生成する関数（case）数 |
| `--batch-size` | `128` | 1 モジュールに入れる関数数（transpile/build を償却） |
| `--inputs` | `3` | 1 case あたりの入力ベクトル数（実行回数は cases × inputs） |
| `--jobs` | CPU 数から算出 | 並列 worker 数 |
| `--out-dir` | `.local/phase20_sroa/run` | レポート・失敗物の出力先 |
| `--base-cli` | 自動準備 | BASE（既定 `3a6ad82...`）の native CLI。無ければ git archive からビルド |
| `--base-args` | 空 | BASE に渡す追加引数 |
| `--candidate-cli` | worktree の `_build/.../main.exe` | candidate CLI |
| `--candidate-args` | 空 | candidate に渡す追加引数（例: `--ssa-simplify=all,alias-mem`） |
| `--shrink` | `1` | 失敗時に縮小を実行する |
| `--max-shrink-failures` | `1` | 縮小する失敗の最大件数 |
| `--max-shrink-trials` | `200` | 1 件あたりの縮小試行上限 |
| `--report` | `<out-dir>/report.json` | JSON レポート |

## 出力

- `report.json`: 設定、総 case 数、実行回数、バックエンド別失敗数、適用カウンタ
  （`ssa_simplify=[...]` の合算）、失敗一覧、縮小結果。
- `failures/case-<caseId>-<backend>/`:
  - `case.wat` / `case.wasm`: 失敗した単一関数モジュール（seed から再生成可能）
  - `meta.json`: master seed、case id、per-case seed、入力、差分フィールド、期待値/実測値
  - `minimized.wat` / `minimized.wasm` / `minimized-meta.json`: 縮小結果（trial 履歴付き）

失敗は「seed（master + caseId）保存」と「縮小」の両方を行います。縮小は
prologue/本体文の削除、`block`/`if`/`loop` の展開、return 式の簡化を候補とし、
各候補を wat2wasm → candidate で再 transpile → JS runner 構築 → V8 オラクルと再比較
して、**差分が再現する候補だけ**を採用します。したがって縮小結果は単独で再現可能です。

## 生成器（`generator.mjs`）

`(masterSeed, caseId)` だけで決定的に生成します。1 case は
`fN(p0 i32, p1 i32) -> i32` で、共有の 1..4 page 非共有メモリ、2 個の mutable i32
global、48 byte の data segment、imported `env.host(i32)->i32` を持ちます。

- 算術: i32 の add/sub/mul/and/or/xor/shl/shr/rotl/rotr、比較、select、eqz/clz、
  div/rem（trap 候補）、i64 経由の wrap/extend/load。
- メモリ: i32/i64 の full/sub-width load/store（符号拡張含む）、offset は
  0/小値/65536/0x7ffffff0/0x80000000/0xffffffff 等。
- 制御: `if/else`、`block + br_if`、回数固定の `loop + br_if`、`unreachable`。
- 副作用: global.set、imported `host` 呼び出し、`memory.grow`（0..4）、
  `memory.fill`/`memory.copy`。
- 意図的に入れる危険形:
  - **wrap alias pair**: store の `i32.add/sub const` 変位と load の
    `memarg.offset` が mod 2^32 で打ち消す組（#98 alias-mem の反例形）。
  - **frame trap pattern**: マスクした frame base の同一スロットへ store 2 回 →
    OOB load → store 1 回（trap 時メモリが中間 store の値であることを要求）。
  - **shadow-stack pattern**: `global.get g0` を `local.tee` で捕まえて frame base
    とし、3 回の store の間に OOB load や host call を挟む形（SROA の trap 保存）。
  - **partial overlap**: store8 → load16_u 等。

host import は V8 オラクル（`observe.mjs` の `makeHostImport`）と生成 MoonBit
runner（`runner.mjs` の `host_fn`）で同一に実装しています:
`calls++; argSum += x; mem32[x & 0xfff0] = x*3+1; return (x ^ 0x5a5a5a5a) + calls`。
ホストがメモリを書き換えるため、call を跨ぐ転送・削除が正しく障壁になるかを
メモリ比較で検出できます。

## 実装ファイル

| ファイル | 役割 |
|---|---|
| `generator.mjs` | 決定的 Wasm/WAT 生成器、batch レイアウト、縮小用 AST |
| `observe.mjs` | オラクル実行、生成 JS 実行、trap 分類、メモリハッシュ、比較 |
| `runner.mjs` | 生成 MoonBit JS runner（`call_N`、メモリ/global/host 観測 API） |
| `worker.mjs` | 1 batch の transpile → `moon build --target js` → 差分実行 |
| `harness.mjs` | 並列オーケストレーション、レポート、失敗保存、縮小呼び出し |
| `shrink.mjs` | 文単位の縮小器（wat2wasm で妥当性を再検証） |
| `harness.test.mjs` | `node:test` 単体テスト（13 件） |

## 制限

- 非共有・単一メモリ・非 atomic のみをランダム生成します。shared memory / atomic /
  SIMD lane / exception handling は生成対象外です（設計上は安全側に拒否）。
- trap kind は V8 と生成 runtime の語彙差に合わせ、算術 trap（div/rem の
  zero/overflow）を `arithmetic` に正規化します。OOB / unreachable は厳密です。
- 10,000 cases は「関数 × 入力」で 30,000 回実行します。ケース数は関数数で数えます。
- `--base-cli` 省略時は `.local/phase20-d/base-src` に BASE を展開してビルドします
  （`.local/` は git 管理外）。
