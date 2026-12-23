# icall_survey

Phase 19 Step 0 の `call_indirect` 分布・テーブル不変性調査用の依存なし Node スクリプトです。
調査結果と解釈は [docs/ssa/phase19/icall_survey.md](../../docs/ssa/phase19/icall_survey.md) にあります。

## 使い方

```sh
# 固定版の実バイナリを /tmp/icall-survey-fixtures に取得（リポジトリには置かない）
bash tools/icall_survey/fetch_fixtures.sh /tmp/icall-survey-fixtures

# 集計（標準出力に JSON、--out でファイル保存）
node tools/icall_survey/survey.mjs --out tools/icall_survey/results \
  /tmp/icall-survey-fixtures/sqlite3.wasm \
  /tmp/icall-survey-fixtures/duckdb-base.wasm \
  /tmp/icall-survey-fixtures/duckdb-threads.wasm \
  /tmp/icall-survey-fixtures/moon/moon_cove.wasm \
  /tmp/icall-survey-fixtures/moon/moon_new.wasm \
  /tmp/icall-survey-fixtures/moon/mooncram.wasm

# 各 call_indirect サイトの候補数も出力
node tools/icall_survey/survey.mjs --detail /path/to/file.wasm
```

`fetch_fixtures.sh` は SQLite Wasm と DuckDB-Wasm の npm tarball（約 21 MB、展開後は engine の
`.wasm` 2 個だけを保持）を取得し、SHA-256 を検証します。`~/.moon/bin` にあれば MoonBit
ツールチェーンの `.wasm` も補助 fixture としてコピーします。

## 集計内容

- セクション: type / import / function / table / export / start / elem / code。
- テーブル: imported / exported、ref type、limits、active elem セグメント数、静的スロット数。
- 書き込み命令: `table.set`、`table.grow`、`table.copy`（dst を書き込み、src は読み取りとして別計上）、
  `table.init`、`table.fill`。読み取りの `table.get` / `table.size` も別計上。
- 到達性: export 関数、start 関数、全 elem セグメントの関数を根とし、`call` / `return_call` /
  `ref.func` を辺に BFS。モジュール全体の件数と到達可能関数内の件数を両方出力。
- `call_indirect`（`return_call_indirect` は `tail: true` として別計上）: table index、type index、
  active elem セグメントから構築した静的テーブル内容のうち関数型が一致するスロット数。
  バケットは `0` / `1` / `2-4` / `5+`。

スクリプトはバリデータではなく調査用スキャナです。GC proposal の型形式（`0x50` など）と
`0xfb` 命令には対応していません。その場合は例外で停止します。
