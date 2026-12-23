# Phase 19 Step 0 調査: `call_indirect` 分布とテーブル不変性

- 調査日: 2026-12-23
- 基準: `main` `8051942`（作業ブランチ `feat/phase19-step0-survey`、成果物は新規ファイルのみ）
- 対象: リポジトリ内外の実 Wasm バイナリ 6 個（合計 71,591,721 bytes、定義関数 117,656 個）
- ツール: [tools/icall_survey/survey.mjs](../../../tools/icall_survey/survey.mjs)（依存なし Node 26）
- 生データ: [tools/icall_survey/results/](../../../tools/icall_survey/results/)（`aggregate.json` と各バイナリの JSON）

## 0. 結論（Step 4 への要約）

1. **静的な単一候補昇格（1 候補）はごく僅か。** 全 187,399 サイト中 1 候補は **69 サイト（0.037%）**、
   0/1/2–4 を全部足しても **335 サイト（0.18%）**。残り **187,064 サイト（99.82%）は 5 候補以上**。
2. **主要 `call_indirect` は型だけでは絞れない。** DuckDB base の型 0 は 60,600 サイトすべてが
   6,182 個の静的候補を持つ。型 1 は 15,093 サイト×4,928 候補、型 2 は 6,329 サイト×2,797 候補。
   `call_indirect` の型一致候補数は同一 (table, type) では定数なので、ホットな型ほど候補集合が大きい。
3. **funcref ディスパッチテーブルはモジュールコードからは全く書き換えられていない。**
   6 バイナリ中 6 個の funcref テーブルで `table.set` / `grow` / `copy` / `init` / `fill` がすべて 0 件
   （到達可能関数内も 0）。`copy` / `init` / `fill` は全バイナリで 0 件、書き込みは MoonBit の
   externref テーブルに対する `set` 2 + `grow` 1 のみ。
4. **ただし SQLite / DuckDB のディスパッチテーブルは export されている。**
   `__indirect_function_table` として export されており、ホスト JS が書き換え得るため、
   モジュールコードの無書き込みだけでは静的昇格の健全性は保証されない。
   MoonBit の funcref テーブル（table 1）は未 export・無書き込みでホストから隔離されている。
   **テーブル単位の判定が必須**で、モジュール全体の「テーブル書き込みの有無」で判定すると
   MoonBit の不変な funcref テーブルまで除外してしまう（MoonBit は externref の table 0 のみ可変）。
5. **推奨:** 単一候補の無条件静的昇格を Step 4 の主要な最適化にするのは割に合わない（上限 0.04%）。
   やるなら (a) ホットサイトに限定した guarded/speculative devirtualization、(b) テーブル不変性を
   前提にした候補列挙・間接呼び出しのインライン化・型ベースの推論、のどちらか。静的な
   1 候補昇格は小さい掃除としては可能だが性能レバーではない。

## 1. 対象バイナリと入手性

| fixture | 入手元 | bytes | SHA-256 |
|---|---|---:|---|
| `sqlite3.wasm` | `@sqlite.org/sqlite-wasm@3.55.0-build1` `dist/sqlite3.wasm`（`tools/build_example/main.mbt` の既定版） | 909,466 | `179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5` |
| `duckdb-base.wasm` | `@duckdb/duckdb-wasm@1.33.1-dev128.0` `dist/duckdb-base.wasm`（`tools/duckdb_legacy_eh/run-sql.sh` の固定版） | 33,733,211 | `76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119` |
| `duckdb-threads.wasm` | 同上 `dist/duckdb-threads.wasm` | 33,748,435 | `a5d97cd38500219dcd2b446d29c37988193103c93944441a2714d8c663facee3` |
| `moon_cove.wasm` | ローカル導入済み MoonBit ツールチェーン `~/.moon/bin/moon_cove.wasm` | 948,565 | `0e1dc2f9c8f6067a69afa1e54d2c2438279e2e7e8c278436ade96c199fa5023b` |
| `moon_new.wasm` | 同上 `~/.moon/bin/moon_new.wasm` | 908,293 | `88c93b970d61cf85631f4d4564ad847704ce9ef93d2eef1923e8119d563f6989` |
| `mooncram.wasm` | 同上 `~/.moon/bin/mooncram.wasm` | 1,343,751 | `3beb1bc3b5815fc1398711787aac0e66b66ff680ee71ac7daaec522f2d51de82` |

- リポジトリに追跡された `.wasm` は 0 個。`.wat` は `tools/check_shared_atomics/fixture.wat` と
  `tools/duckdb_legacy_eh/fixture.wat` の 2 個だけだが、どちらもテーブル・`call_indirect` を含まない
  手書きの小 fixture なので実ワークロード集計には含めていない。
- DuckDB は npm tarball（約 21 MB）から engine の `.wasm` 2 個だけを抽出した。base の SHA-256 は
  `run-sql.sh` の固定値と一致。
- **unkernel は未取得。** `examples/unkernel_boot/README.md` は `unkernel-up.wasm` を参照するが
  取得 URL がなく、`https://github.com/f4ah6o/unkernel` は 404、ローカルキャッシュにも見つからなかった。
  このため unkernel の数値は本調査に含まれない。
- `~/.moon/bin/moonlex.wasm`（149,308 bytes）と `moonyacc.wasm`（305,622 bytes）は GC proposal の
  型形式（`0x50`）と `0xfb` 命令を使うため、調査スクリプトが停止し、導入済み wabt も
  デコードできない。補助 fixture から除外した（テーブルセクションは count 0）。
- 再取得と再実行:

```sh
bash tools/icall_survey/fetch_fixtures.sh /tmp/icall-survey-fixtures
node tools/icall_survey/survey.mjs --out tools/icall_survey/results \
  /tmp/icall-survey-fixtures/sqlite3.wasm \
  /tmp/icall-survey-fixtures/duckdb-base.wasm \
  /tmp/icall-survey-fixtures/duckdb-threads.wasm \
  /tmp/icall-survey-fixtures/moon/moon_cove.wasm \
  /tmp/icall-survey-fixtures/moon/moon_new.wasm \
  /tmp/icall-survey-fixtures/moon/mooncram.wasm
```

## 2. 計測方法

- **テーブル不変性**: 全関数本体を命令デコードし、テーブル番号付きで
  `table.set` (0x26)、`table.grow` (0xfc 15)、`table.copy` (0xfc 14)、`table.init` (0xfc 12)、
  `table.fill` (0xfc 17) を数える。`table.copy` は dst を書き込み・src を読み取りとして別計上。
  `table.get` (0x25) / `table.size` (0xfc 16) は読み取り専用として別計上。
  あわせて import / export、limits、active elem セグメント数を記録。
- **到達性**: 根 = export 関数 + start 関数 + 全 elem セグメント（active/passive/declarative）の関数。
  辺 = `call` / `return_call` / `ref.func`。import 関数は到達可能として扱う（本体なし）。
  全 6 バイナリで定義関数はすべて到達可能で、全関数集計と到達可能集計は一致した。
- **静的候補数**: active elem セグメントだけをテーブルの初期内容とする。offset は定数式を評価し
  （全セグメント評価可能）、後続セグメントは先行スロットを上書きする。passive/declarative
  セグメントと `elem.drop` は静的内容に含めない。スロットの関数の型（params/results の構造的一致）が
  `call_indirect` の type index の関数型と一致するスロット数を候補数とする。
  バケットは `0` / `1` / `2-4` / `5+`。`return_call_indirect` は存在せず 0 件。
- **限界**: 動的プロファイルではない。候補数はテーブルが不変でホストに書き換えられない場合のみ
  実行時の候補集合と一致する。export されたテーブルはホストから変更可能なので、
  「モジュールコードに書き込みなし」と「静的に健全」を分けて報告する。

## 3. `call_indirect` 分布

| バイナリ | 定義/import 関数 | table 数 | dispatch table 静的スロット | `call_indirect` | 0 | 1 | 2–4 | 5+ | 最大候補 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `sqlite3.wasm` | 2,742 / 36 | 1 | 640 | 630 | 32 (5.08%) | 7 (1.11%) | 9 (1.43%) | 582 (92.38%) | 147 |
| `duckdb-base.wasm` | 54,897 / 144 | 1 | 25,161 | 91,833 | 0 | 21 (0.02%) | 82 (0.09%) | 91,730 (99.89%) | 6,182 |
| `duckdb-threads.wasm` | 55,312 / 163 | 1 | 25,224 | 91,954 | 11 (0.01%) | 24 (0.03%) | 83 (0.09%) | 91,836 (99.88%) | 6,220 |
| `moon_cove.wasm` | 1,494 / 119 | 2 | 645 | 927 | 0 | 12 (1.29%) | 17 (1.83%) | 898 (96.87%) | 403 |
| `moon_new.wasm` | 1,652 / 150 | 2 | 766 | 1,158 | 0 | 4 (0.35%) | 15 (1.30%) | 1,139 (98.36%) | 506 |
| `mooncram.wasm` | 1,559 / 113 | 2 | 601 | 897 | 0 | 1 (0.11%) | 17 (1.90%) | 879 (97.99%) | 400 |
| **合計** | **117,656 / 725** | **9** | — | **187,399** | **43 (0.02%)** | **69 (0.04%)** | **223 (0.12%)** | **187,064 (99.82%)** | — |

補足:

- `call_indirect` は全サイトが funcref ディスパッチテーブル（SQLite/DuckDB は table 0、MoonBit は
  table 1）を対象にしている。`return_call_indirect` は全バイナリ 0 件。
- DuckDB base の型別上位: 型 0 = 60,600 サイト（各 6,182 候補）、型 1 = 15,093（4,928）、
  型 2 = 6,329（2,797）、型 6 = 1,790（216）、型 4 = 1,681（1,991）。
  候補数は (table, type) ごとに定数で、サイト数が多い型が必ずしも少候補ではない。
- `duckdb-threads.wasm` の 0 候補 11 サイトは、active elem セグメント上の静的テーブルに一致型の
  関数が存在しないサイト。テーブル書き込み命令は 0 件なので、到達すれば trap する経路または
  ホストが export テーブルを埋める前提のコードと考えられる（静的に trap と畳むには export の
  扱いを別途決める必要がある）。
- SQLite の 0 候補 32 サイトも同様に静的には一致なし。SQLite はテーブルを export している。

## 4. テーブル不変性

書き込み命令の内訳（`all` = 全関数、`reach` = 到達可能関数。全 6 バイナリで両者は一致）。

| バイナリ | table | ref type | imported | exported | min / max | active elem seg | 静的スロット | set | grow | copy | init | fill | get | size | 書き込み合計 (all = reach) | モジュールコード不変 | ホスト隔離 |
|---:|---|---|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|---|---|
| `sqlite3.wasm` | 0 | funcref | no | yes (`__indirect_function_table`) | 641 / – | 1 | 640 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | **yes** | no (exported) |
| `duckdb-base.wasm` | 0 | funcref | no | yes (`__indirect_function_table`) | 25,162 / – | 1 | 25,161 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | **yes** | no (exported) |
| `duckdb-threads.wasm` | 0 | funcref | no | yes (`__indirect_function_table`) | 25,225 / – | 1 | 25,224 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | **yes** | no (exported) |
| `moon_cove.wasm` | 0 | externref | no | no | 0 / – | 0 | 0 | 2 | 1 | 0 | 0 | 0 | 1 | 1 | 3 = 3 | no | no |
| `moon_cove.wasm` | 1 | funcref | no | no | 646 / 646 | 1 | 645 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | **yes** | **yes** |
| `moon_new.wasm` | 0 | externref | no | no | 0 / – | 0 | 0 | 2 | 1 | 0 | 0 | 0 | 1 | 1 | 3 = 3 | no | no |
| `moon_new.wasm` | 1 | funcref | no | no | 767 / 767 | 1 | 766 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | **yes** | **yes** |
| `mooncram.wasm` | 0 | externref | no | no | 0 / – | 0 | 0 | 2 | 1 | 0 | 0 | 0 | 1 | 1 | 3 = 3 | no | no |
| `mooncram.wasm` | 1 | funcref | no | no | 602 / 602 | 1 | 601 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | **yes** | **yes** |

集計:

- テーブルは全 9 個が定義テーブルで、**import されたテーブルは 0 個**。
- **funcref ディスパッチテーブル 6/6 がモジュールコードから不変**（`set`/`grow`/`copy`/`init`/`fill`
  すべて 0、到達可能関数内も 0）。active elem セグメントは各 1 個、passive/declarative は 0 個。
- 書き込みがあるのは MoonBit の externref テーブル（table 0）3 個だけで、各 `table.set` 2 件 +
  `table.grow` 1 件（到達可能）。これらは `call_indirect` の対象ではない。
- `table.copy` / `table.init` / `table.fill` は全 9 テーブルで 0 件。読み取りの `table.get` /
  `table.size` も MoonBit の externref テーブルで各 1 件のみ。
- **export されたテーブルは 3 個**（SQLite、DuckDB base、DuckDB threads の
  `__indirect_function_table`）。モジュールコードに書き込みがなくても、ホストが
  `WebAssembly.Table.set` / `grow` で変更できる。したがってこの 3 バイナリの静的最適化は
  「ホストが当該 export を書き換えない」という closed-world 前提か、実行時ガードが必要。
- MoonBit の funcref テーブル table 1 は未 export・未 import・無書き込みで、**ホストからも
  モジュールコードからも不変**。静的候補列挙を健全に使える。
- 全バイナリで全定義関数が到達可能（根 = export + start + elem 関数）。未到達関数に隠れた
  テーブル書き込みはない。

## 5. 検証

- 導入済み wabt `wasm-objdump -d` と突き合わせ:
  - `sqlite3.wasm`: `call_indirect` 630 件、テーブル書き込み系 0 件 — 一致。
  - `duckdb-base.wasm`: `call_indirect` 91,833 件、書き込み系 0 件、`return_call_indirect` 0 件 —
    一致。型 index ヒストグラム（型 0: 60,600、型 1: 15,093、型 2: 6,329、型 6: 1,790、…）も完全一致。
  - `duckdb-threads.wasm`: `call_indirect` 91,954 件、書き込み系 0 件 — 一致。型ヒストグラムも一致。
- MoonBit の 3 バイナリは導入済み wabt が新しい `ref.null` の heaptype でデコード停止する
  （`expected valid ref.null type (got -0xe)`）ため wabt 比較はできない。スクリプトは全関数本体を
  境界どおりに読み切っており、結果 JSON には関数数・テーブル数・型数を記録している。
- 生データは `tools/icall_survey/results/*.json`。`aggregate.json` に合計、各 `<name>.wasm.json` に
  バイナリ単位の features / reachability / tables / tableWrites / callIndirect 集計を保存。

## 6. Step 4 への含意

- **静的 1 候補昇格の上限**: 187,399 サイト中 69 サイト（0.037%）。DuckDB base では 91,833 中 21 件
  （0.023%）、SQLite では 630 中 7 件（1.1%）、MoonBit 3 バイナリでは合計 17 件（0.57%）。
  コードサイズ・命令数の削減としては小さいが、性能最適化の柱にはならない。
- **2–4 候補を含めても 0.18%**。5 候補以上が 99.82% を占め、ホットな型（DuckDB 型 0 など）は
  数千の一致候補を持つ。静的な候補集合の列挙だけで特定ターゲットへ devirtualize するのは
  非現実的で、候補集合を使うなら「不変テーブル上の型フィルタ」としての利用に留まる。
- **テーブル不変性は十分に強いがテーブル単位**: funcref ディスパッチテーブルは全 6 個で
  書き込みゼロ。一方で MoonBit の externref table 0 は書き込みがあるので、モジュール全体で
  「書き込みが 1 件でもあれば不変でない」と判定すると MoonBit の dispatch table を誤って除外する。
  Step 4 の不変性判定は必ずテーブル index ごとに行うこと。
- **健全性の境界**: SQLite/DuckDB の dispatch table は export されている。静的最適化を無条件に
  適用するには、ホストが `__indirect_function_table` を変更しないという前提を明示するか、
  テーブル内容のバージョン/スロット値ガードを入れる必要がある。MoonBit の table 1 は
  ホスト隔離されているため、そのまま不変前提を置ける。
- **0 候補サイト**: 合計 43 件（SQLite 32、DuckDB threads 11）。不変・ホスト隔離が証明できる
  テーブルなら trap 畳み込みの候補になるが、export されたテーブルではホストが埋める可能性が
  残るため、そのまま trap と決め打ちしないこと。
- **推奨する Step 4 の方向性**: 静的な 1 候補昇格を主目的にせず、(a) 不変な dispatch table を
  前提にした候補集合の型ベース解析・間接呼び出しのインライン化・devirtualization の guarded 版、
  (b) ホットな間接呼び出しへの実行時型フィードバック/テーブルガード、のいずれかを検討する。
  1 候補昇格自体は実装が容易なら補助的に入れてよいが、期待効果は 0.04% のサイトに限られる。
