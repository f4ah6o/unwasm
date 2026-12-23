# Phase 20 実アプリケーション性能ベンチマーク（Real-world Benchmark）

- 基準 BASE: `3a6ad82bd97108cebaa1b2e99df7f8ed7414fb09`（PR #102 マージ後 main）
- 作業ブランチ: `feat/phase20-a-realworld-bench`（worktree `/Users/fu2hito/src/unwasm/.worktrees/p20-a`）
- ランナー: `tools/phase20/`（新規のみ。`tools/perf_compare/`、`tools/phase19/`、`tools/duckdb_legacy_eh/`、`internal/` は未変更）
- 生データ: `.local/phase20-a/`（fixture、生成物、`*_results.json`、CPU profile。リポジトリ外キャッシュで追跡しない）
- 変更範囲: `tools/phase20/`、`docs/ssa/phase20-benchmark.md`、`.local/phase20-a/` のみ

## 0. 環境と測定上の注意

| 項目 | 値 |
|---|---|
| OS / CPU / RAM | macOS 26.5.2 (25F84) / Apple M4 / 16 GiB |
| Node.js | v26.15.1（V8 `14.6.202.34-node.59`） |
| MoonBit | `moon 0.1.20261126 (ccd306a)` / `moonc v1.0.0-rc1+3c0520448` |
| 補助ツール | wasm-tools 1.264.0（`/tmp/phase20-tools`、`hash_mix.wat` の parse のみ）。DuckDB SQL 経路は wasm-tools 不要 |
| 負荷 | 測定中に他エージェントの `moon test/build` が走り、loadavg は 5〜87 の範囲で変動。各結果 JSON に `loadavg_start` / `loadavg_end` を記録 |

**この文書の時間値は、負荷に依存しない指標（成功/失敗、生成サイズ、RSS、トークン数、profile の自己時間比、結果一致）を主たる根拠とし、実行時間・倍率は「高負荷下の参考値」として扱う。** 静穏時の受理値が必要な場合は §10 のコマンドを loadavg が下がった時点で再実行し、`.local/phase20-a/` の JSON を差し替える。

また DuckDB legacy EH README は split ESM の検証済みコンパイラを `MoonBit 1.0.0-rc2+ca74ebe6d` としているが、手元は `moonc rc1+3c0520448` である。この差は §3 の結果に明記する。

## 1. fixture の出所・バージョン・ライセンス・SHA-256

バイナリはリポジトリにコミットしない。`node tools/phase20/fixtures.mjs fetch` が `.local/phase20-a/fixtures/` に取得し、下表の SHA-256 とバイト数を検証してからランナーが使用する。`verify` はオフラインで再検証する。

| fixture | 出所 | バージョン | ライセンス | bytes | SHA-256 |
|---|---|---|---|---:|---|
| `duckdb-base` | npm `@duckdb/duckdb-wasm` `dist/duckdb-base.wasm`（tarball の SHA-512 は `run-sql.sh` の固定値と一致） | 1.33.1-dev128.0 | MIT | 33,733,211 | `76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119` |
| `duckdb-threads` | 同パッケージ `dist/duckdb-threads.wasm` | 1.33.1-dev128.0 | MIT | 33,748,435 | `a5d97cd38500219dcd2b446d29c37988193103c93944441a2714d8c663facee3` |
| `sqlite3` | `@sqlite.org/sqlite-wasm@3.55.0-build1` `dist/sqlite3.wasm`（`tools/icall_survey/fetch_fixtures.sh` と同一） | 3.55.0-build1 | npm パッケージ Apache-2.0、SQLite 本体 public domain | 909,466 | `179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5` |
| `unkernel-up` | `pithings/unkernel` GitHub Release `unkernel-up.wasm`（`examples/unkernel_boot/README.md` が参照する名前。上流リポジトリは `f4ah6o/unkernel` ではなく `pithings/unkernel`） | v0.3.0-261211-8c60aa6 | GPL-2.0-or-later（同梱 Linux 7.3 GPL-2.0、BusyBox 1.37.0 GPL-2.0。`THIRD-PARTY.md` を同時取得） | 11,081,691 | `00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69` |
| `hash_mix`（合成） | `tools/phase20/hash_mix.wat` を wasm-tools 1.264.0 で parse。WAT の SHA-256 は `155982d8…d161b228c` | — | unwasm リポジトリと同一 | 138 | `43306b3a3e45fcb0e88930975f6a0cc45e2cdbbe054fc8631b5babb91c5dcb6a` |

- DuckDB の tarball SHA-512（base64）: `XiDStGvwCWes6WOrHwfXQhB2as83hSvqk372GaYaYbTezH+X1Yr7TfSBJBh02MXKbGoLP8bFqhtP/868x52CGQ==`（`run-sql.sh` と一致）。
- unkernel の参考実行では公式 npm SDK `unkernel@0.3.0-261211-8c60aa6` の `dist/unkernel.wasm`（13,346,400 bytes、SHA-256 `462be42ae29e3b0797dbb49fd55bf1a092d8b7f31c4dcd781c42038edd52d61b`）を使用した。これは `unkernel-up.wasm` とは別の成果物である。
- 取得・検証ログ: `node tools/phase20/fixtures.mjs fetch` → 4 fixture すべて `PASS`。

## 2. ランナー構成

| ファイル | 役割 |
|---|---|
| `tools/phase20/fixtures.mjs` | fixture manifest、ダウンロード、SHA-256/サイズ検証、`manifest` 出力 |
| `tools/phase20/lib.mjs` | 統計（中央値/p25/p75/p95）、`/usr/bin/time -l`・GNU `-v` の RSS/wall 解析、CPU profile 集計、hotspot 分類、CLI 適用数解析（純粋関数） |
| `tools/phase20/duckdb.mjs` | DuckDB の fixture→npm host→transpile→MoonBit compile→split ESM→SQL→サイズ→profile の各段階を分離実行し JSON 化 |
| `tools/phase20/duckdb_sql_workload.mjs` | 生成エンジンを upstream Emscripten host で起動し、SQL を JS オラクルと照合。各クエリの定常時間、init 時間、RSS、結果を JSON 化 |
| `tools/phase20/unkernel.mjs` | unkernel-up の transpile/RSS/生成サイズ。`--initrd` 指定時のみ `examples/unkernel_boot` で変換レーン起動 |
| `tools/phase20/unkernel_original.mjs` | 参考: 元の upstream `unkernel.wasm` を公式 Node SDK で起動し、shell 到達・決定的 workload・RSS を測定（unwasm 生成物ではない） |
| `tools/phase20/transpile_probe.mjs` | 任意 fixture の transpile/RSS/生成サイズ、必要なら JS compile と split ESM build |
| `tools/phase20/synthetic.mjs` | core4+K1〜K4 を既存 `tools/perf_compare/run.mjs` で実行、`hash_mix` の default vs `demand-i64`、CPU profile |
| `tools/phase20/hash_mix.wat` / `hash_mix_js_run.mjs` | 合成 i64 wrap カーネルと JS bundle 実行子 |
| `tools/phase20/phase20.test.mjs` | `node --test` 用の単体テスト（12 件） |

## 3. DuckDB-Wasm base（最優先）

### 3.1 パイプラインとサイズ（すべてローカルで成功）

`node tools/phase20/duckdb.mjs --work-dir .local/phase20-a/duckdb --reuse-generated --iters 10 --warmup 1 --profile` の各段階。fixture は §1 の `duckdb-base`（33,733,211 B）。ホストは npm `@duckdb/duckdb-wasm@1.33.1-dev128.0` の upstream Emscripten glue（`dist/duckdb-node-blocking.cjs`）と `apache-arrow@17.0.0` を `.local/phase20-a/duckdb/pkg` に導入（npm install 3.04 s）。生成エンジンは `tools/duckdb_legacy_eh/emscripten-host.mjs` を無変更で import して起動した。

| 段階 | 結果 | wall | user / sys | 最大 RSS | 生成物・備考 |
|---|---|---:|---:|---:|---|
| transpile（`cmd/main` release、既定 SSA） | **PASS** exit 0 | 485.62 s | 272.57 s / 5.82 s | 1,386,070,016 B（1.29 GiB） | 220 chunks、54,897 live funcs、452 files、data.bin 2,215,716 B。`direct_calls=92068`、`indirect_calls=396168`、`icall_promoted=0`、`icall_inlined=0` |
| 生成ソース | — | — | — | — | **2,320,636,833 B**（2.16 GiB、453 files）。`.mbt` 228 files・2,298,007,985 B、最大 `chunk_000/funcs.mbt` 209,124,684 B |
| `moon build --target js --release` | **PASS**（0 errors、137,745 warnings） | 1,607.69 s（26.8 分） | 1,485.36 s / 901.81 s | 5,356,224,512 B（4.99 GiB） | 222 tasks、220 chunks + boot + rt の JS `.core` 化。高負荷下で 26 分を要した |
| `tools/build_split_js`（無変更） | **PASS** | 188.20 s（3.14 分） | 406.65 s / 32.26 s | 5,389,647,872 B（5.02 GiB） | 220 ESM chunks / 54,897 funcs / 220 registrations、`index.mjs` 含む 221 files |
| 成果物サイズ（split ESM `.mjs` + index） | — | — | — | — | raw **643,553,844 B**（613.7 MiB）、gzip -9 **74,826,890 B**（71.4 MiB）、brotli quality 5 **55,734,885 B**（53.2 MiB）。圧縮は per-file stream 合計（tar ヘッダなし）、gzip 6.81 s / brotli 5.65 s |

- CLI の SSA 適用数: `addr=683538, bce=54701, expr=1212821, cse=409068, range=780338, dce=185972, constprop=24622, load-fwd=2494, store-elim=4, licm=8, loop-guard=37, loop-unroll-adaptive=27` ほか。不適用は `bce:not-provable=2183584`、`addr:unproven=1554747`、`expr:budget=1156481`、`expr:memory=1464847`、`expr:state=681823` など。
- 生データ: `.local/phase20-a/duckdb/{transpile.stdout,transpile.stderr,moon_compile.stderr,split.stdout,split.stderr,duckdb_results.json}`。`moon_compile.stderr` は警告のため 70 MB ある。
- **タイムスタンプ記録**: 上記 wall は loadavg 19〜62 の高負荷下の参考値。RSS とサイズは負荷に依存しない。

### 3.2 SQL ワークロードの結果セット一致（ローカルで PASS）

`tools/phase20/duckdb_sql_workload.mjs` を修正後の DDL で 1 回実行し、全 10 クエリが JS オラクルと一致した（`.local/phase20-a/duckdb/sql_results_local.json`、`status: PASS`、`failures: []`、DuckDB 報告バージョン `v2.0.1`）。

| クエリ ID | 内容 | 結果 | 行数 | 時間（1 sample、参考値） |
|---|---|---|---:|---:|
| `select_42` | `SELECT 42::INTEGER AS answer` | PASS | 1 | 19.80 ms |
| `sum_count_avg` | SUM/COUNT/AVG（VALUES 4 行） | PASS | 1 | 349.54 ms |
| `group_by` | GROUP BY + NULL を含む集計 | PASS | 2 | 218.47 ms |
| `order_by` | ORDER BY DESC | PASS | 5 | 31.23 ms |
| `hash_join` | `range(1000)` 同士の INNER JOIN + 集計 | PASS | 1 | 321.65 ms |
| `integer_aggregate` | `range(0,100000)` の SUM/MIN/MAX/COUNT | PASS | 1 | 162.47 ms |
| `bigint_arithmetic` | 2^53+1 の加算、BIGINT 乗算、ゼロ減算 | PASS | 1 | 35.18 ms |
| `string_filter` | LIKE 'alp%' + ORDER BY | PASS | 3 | 325.81 ms |
| `tpch_q1_synthetic` | TPC-H Q1 の SQL 文を合成 lineitem 20,000 行に適用 | PASS | 6 | 10,448.95 ms |
| `tpch_q6_synthetic` | TPC-H Q6 の SQL 文を合成 lineitem に適用 | PASS | 1 | 3,694.61 ms |

- **ハッシュ結合の確認**: `EXPLAIN` の物理プラン文字列に `Hash Join`（`Join Type: INNER`, `Conditions: v = v`）が含まれる。Q1 は `Order By` と集計、Q6 は `Ungrouped Aggregate` + `Seq Scan` を含む。
- **TPC-H の位置づけ**: 公式 dbgen ではなく、決定的な合成 `lineitem`（20,000 行、1993-01-01 から 2,200 日周期）に対する **TPC-H Q1/Q6 のクエリ本文**である。`INSTALL tpch; LOAD tpch; CALL dbgen(sf=0.01)` は **未対応**（`IO Error: Extension ".../wasm_eh/tpch.duckdb_extension.wasm" could not be loaded ... LinkError: WebAssembly.Instance(): Import #1 "env" "__indirect_function_table": table import requires a WebAssembly.Table`）。したがって公式 TPC-H データでの実行は未実施。
- **実行時初期化の内訳**（同一 PASS run、高負荷下の参考値）: Node モジュール require 32.23 ms、`loadDuckDbEngine`（220 chunk の dynamic import / `registerAll` と data/meta 読込を含む）8,831.89 ms、`db.instantiate()` 213.76 ms、`db.connect()` 1.18 ms、合成 lineitem 作成 1,852.01 ms。engine 呼び出しカウンタは `export=207, host=406, dynamicCallbacks=263`。
- **プロセス最大 RSS**: Node `process.resourceUsage().maxRSS` = 1,762,592 kB（約 1.68 GiB）。ただしこれはエンジン初期化 + 全クエリ（Q1/Q6 の大きな集計を含む）の最大値で、起動だけの RSS ではない。
- **失敗の経緯（重要）**:
  1. 最初の SQL 実行は **FAIL**。原因はランナー側の合成テーブル DDL で、`range()` の `i` が BIGINT なのに `DATE '1993-01-01' + (i % 2200)` と書いたことによる Binder Error（`No function matches ... +(DATE, BIGINT)` 相当、`sql.stderr` に SQL の LINE 3 と関数一覧）。これは unwasm 生成コードの不具合ではない。
  2. DDL を `DATE '1993-01-01' + CAST((i % 2200) AS INTEGER)` に修正して再実行し、上表の通り **10/10 PASS**。
  3. 複数サンプル（5 回）と CPU profile を同時に取る再実行は時間・負荷のため途中で打ち切り（`sql_results.json` なし）。したがって上表の時間は 1 sample のみで、定常中央値ではない。
  4. 手元の MoonBit は `moon 0.1.20261126` / `moonc rc1` で、DuckDB legacy EH README の検証済み `moonc rc2` とは異なる。それでも上記の SQL 10 クエリは PASS したが、README が警告する split ESM の Result 形状互換性を rc2 で再確認したわけではない。CI の `phase18-integration` は pin ツールチェーンで `tools/duckdb_legacy_eh/run-sql.sh` の DuckDB SQL を PASS しており、ローカル PASS と矛盾しない。
- **未実行**: DuckDB の CPU profile（§7.3）、複数サンプルの定常時間、threads 版、browser、wasm target、公式 TPC-H データ。

## 4. unkernel

### 4.1 fixture と入手性

`unkernel-up.wasm` は `pithings/unkernel` の GitHub Release `v0.3.0-261211-8c60aa6` から取得できる（11,081,691 B、SHA-256 `00c447f7…84b69`）。上流リポジトリの `guest/base/build.sh` は Alpine の静的 BusyBox と guest ツールをビルドして `base.cpio` を作るが、Release 資産にも npm パッケージ `unkernel@0.3.0-261211-8c60aa6` にも **`initrd.bin` は含まれない**。`examples/unkernel_boot` は `initrd.bin` を `boot_read_file(b"initrd.bin")` または `--embed-initrd` で要求し、無い場合は `/init` に到達できない。worktree・`/tmp`・`~/.cache/unkernel` を探索したが `initrd.bin` / `initramfs` は存在しなかった。

### 4.2 変換レーン（unwasm 生成物）の実測

`node tools/phase20/unkernel.mjs --out-dir .local/phase20-a/unkernel`（`.local/phase20-a/unkernel/unkernel_results.json`）:

| 段階 | 結果 | wall | user / sys | 最大 RSS | 備考 |
|---|---|---:|---:|---:|---|
| transpile（`cmd/main` release、既定 SSA） | **PASS** exit 0 | 784.12 s | 91.74 s / 7.59 s | 209,043,456 B（199 MiB） | 64 chunks、15,849 live funcs、140 files、data.bin 1,594,345 B |
| 生成ソース | — | — | — | — | 269,932,377 B（141 files）。`.mbt` 72 files・264,944,350 B、最大 `chunk_062/funcs.mbt` 28,196,946 B |
| 変換レーンの起動・シェル到達・workload・guest peak memory | **未実行（not_run）** | — | — | — | `initrd.bin` が上流 release に無い。`--initrd <path>` を渡した場合のみ `examples/unkernel_boot` をビルドして起動する実装は用意したが、実行していない |

- CLI 統計: `direct_calls=26631`、`indirect_calls=67899`、`icall_promoted=0`、`icall_inlined=0`。SSA 適用 `addr=378565, bce=39244, expr=498388, cse=295552, range=331050, dce=12999, load-fwd=592, store-elim=332, licm=324` ほか。不適用 `bce:not-provable=439953`、`expr:budget=894183`、`range:unbounded=798811` など。
- wall 784 s は loadavg 40〜130 の高負荷下の参考値。user 91.74 s と生成サイズ・RSS は負荷に依存しない。

### 4.3 参考: 元の upstream `unkernel.wasm` を公式 Node SDK で実行

**これは unwasm 生成物ではなく、変換前の元 Wasm のアプリケーション挙動を確認した reference である。** `node tools/phase20/unkernel_original.mjs .local/phase20-a/unkernel-original .local/phase20-a/unkernel-original/original_results.json --samples 3`（SDK `unkernel@0.3.0-261211-8c60aa6`、`dist/unkernel.wasm` 13,346,400 B、SHA-256 `462be42a…d52d61b`）。負荷が高く 3 サンプルのばらつきが大きいため中央値のみ参考。

| 指標 | 中央値（3 samples） | 備考 |
|---|---:|---|
| `createKernel()` 完了 | 38.5 ms | 元 Wasm の instantiate を含む |
| shell prompt (`~ #`) 到達 | 93.6 ms | `createKernel` 呼び出し開始から。範囲 99.9〜468.7 ms と負荷で変動 |
| `echo phase20-ok` | 30.9 ms | shell 往復の対照 |
| `seq 1 100000 \| sha256sum` | 325.1 ms | 期待 SHA-256 `b2bc7d3f…d590f` と一致 |
| `echo 's=0; for(i=1;i<=2000;i++) s += i*6364136223846793003; s' \| bc` | 96.0 ms | 多倍長整数。期待値 `12734636583917432799003000` と一致 |
| `dd if=/dev/zero of=/tmp/phase20.bin bs=1M count=64; sha256sum` | 827.3 ms | 64 MiB の guest tmpfs 書き込み + ハッシュ。期待 SHA-256 `3b6a07d0…c421351` と一致 |
| `free` | 33.0 ms | 対照 |
| host プロセス最大 RSS | 403,488 kB（約 394 MiB） | 3 回の起動・全 workload を含むプロセス全体のピーク |

- 全 workload の出力は事前計算したオラクルと一致。非決定的な要因は wall 時間（負荷・スケジューリング）と boot 時間で、出力値（ハッシュ・整数値）は決定的だった。
- **変換レーンとの比較はできない**: 変換レーンは initrd 不在で起動未実行のため、起動時間倍率・guest peak memory・i64/memory 負荷の比較値は存在しない。上表を unwasm の性能として引用してはならない。

## 5. SQLite Wasm

`node tools/phase20/transpile_probe.mjs sqlite3 --build-js` の実測（`.local/phase20-a/probe/sqlite3/probe_results.json`）。高負荷下のため wall は参考値、user/sys/RSS/サイズは比較的安定した指標。

| 段階 | 結果 | wall | user / sys | 最大 RSS | 備考 |
|---|---|---:|---:|---:|---|
| transpile（`cmd/main` release） | PASS exit 0 | 60.81 s | 14.55 s / 0.40 s | 415,399,936 B（396 MiB） | 2,742 live funcs、11 chunks、34 files、data.bin 95,426 B |
| 生成ソース | — | — | — | — | 112,919,145 B / 35 files（`.mbt` 19 files・112,247,818 B、最大 `chunk_008/funcs.mbt` 47,448,344 B） |
| `moon build --target js --release` | PASS（690 warnings, 0 errors） | 40.95 s | 60.21 s / 1.99 s | 3,892,412,416 B（3.62 GiB） | 生成 11 chunk の JS `.core` 化 |
| `tools/build_split_js` | PASS | 19.81 s | 22.25 s / 1.21 s | 3,034,349,568 B（2.83 GiB） | 11 chunks / 2,742 funcs、ESM `.mjs` + index 12 files・28,345,916 B（27.0 MiB） |

- ssa 適用数（CLI 出力）: `addr=21622, bce=5523, expr=56037, cse=24287, range=39788, dce=3393, load-fwd=12, licm=3, constprop=78` ほか。`bce:not-provable=65404`、`addr:unproven=49305`、`expr:budget=49576` などが主要な不適用理由。
- **未実行**: SQLite の実行（公式 sqlite3.wasm の WASI/Emscripten インポートに対するホスト ABI を Phase 20 では整備していない）。したがって SQL の正しさ・実行速度・起動時間は未測定。transpile とビルド到達性のみの結果である。
- `duckdb-threads` は fixture の取得・ハッシュ検証のみで、transpile 以降は未実行（§10）。

## 6. 合成カーネル（core4 / SIMD K1〜K4 / hash_mix）

### 6.1 core4 + K1〜K4（既存 `tools/perf_compare/run.mjs` を無変更で呼び出し）

`node tools/phase20/synthetic.mjs --out-dir .local/phase20-a/synthetic --sets 3 --warmup 5 --iters 10 --profile` 内で `--no-baseline --suite all --target both --js-modes bundle --sets 3 --warmup 15 --iters 30` を実行。生データは `.local/phase20-a/synthetic/perf_compare.json` / `.tsv`、`synthetic_results.json`。

**loadavg_start 62.57 / end 57.54 の高負荷下の参考値。** p95 が大きく（例: arith original 1.07 ms に対し p95 11.25 ms）、Phase 19 の静穏時受理値とは比較しないこと。全 32 レコードで checksum は original と一致した（不一致 0）。

| workload | wasm original ms | wasm current ms | wasm cur/orig | wasm bytes（orig→cur） | JS orig ms | JS bundle ms | JS cur/orig | JS bytes |
|---|---:|---:|---:|---|---:|---:|---:|---:|
| arith | 1.0715 | 1.1278 | 1.052 | 64→3,870 | 1.0950 | 1.0853 | 0.991 | 197 |
| branch | 0.2861 | 0.2862 | 1.000 | 75→3,902 | 0.2883 | 0.2871 | 0.996 | 229 |
| memory | 0.4081 | 0.2582 | 0.633 | 83→4,032 | 0.8339 | 0.4687 | 0.562 | 772 |
| call | 0.7641 | 0.8279 | 1.083 | 72→4,021 | 0.8977 | 0.9692 | 1.080 | 272 |
| K1 i32x4.sum | 0.0201 | 0.0991 | 4.938 | 234→6,472 | 0.0493 | 0.0838 | 1.700 | 4,470 |
| K2 f32x4.axpy | 0.0601 | 0.2750 | 4.578 | 360→8,881 | 0.0605 | 0.1652 | 2.732 | 9,536 |
| K3 i32x4.dot | 0.0203 | 0.1643 | 8.080 | 295→7,590 | 0.0205 | 0.1224 | 5.956 | 6,443 |
| K4 v128.copy | 0.0216 | 0.0238 | 1.101 | 244→7,326 | 0.0308 | 0.0704 | 2.288 | 5,364 |

- 元 Wasm 比の悪化（K1〜K3 の wasm 4.6〜8.1x）は高負荷による外れ値の影響が大きい。参考: Phase 19 静穏時の同梱 K1〜K4 は wasm 1.84〜3.09x。**この表を最終性能値として採用しない。**
- 静穏時の再実行コマンド: `node tools/phase20/synthetic.mjs --out-dir .local/phase20-a/synthetic-clean --sets 3 --warmup 5 --iters 10 --profile`（内部で perf_compare の warmup 15 / iters 30）。`synthetic_results.json` の `env.loadavg_start/end` が下がっていることを確認してから差し替える。

### 6.2 hash_mix（i64 の mul/xor/add を毎回 `i32.wrap_i64` する合成カーネル）

`tools/phase20/hash_mix.wat`（138 B）を N=20,000,000 で実行。default（無指定）と `--ssa-simplify=all,loop-guard,loop-unroll-adaptive,demand-i64` を比較。両者は loop 規則が同一で `demand-i64` の有無だけが異なる。Wasm オラクルの checksum は `503754579`、全構成・全ターゲットで一致。

| 指標 | default | demand-i64 | 比 |
|---|---:|---:|---:|
| CLI の `demand-i64` 適用数 | なし（キーなし） | 7 | — |
| 生成 `.mbt` バイト | 50,862 | 50,776 | 0.998x |
| 生成 JS bundle バイト（unminified, `--bundle --no-minify`） | 2,101 | 1,970 | 0.938x |
| 生成 JS 内 `BigInt` トークン数 | 6 | 0 | 消滅 |
| 同 `BigInt.asUintN(` | 4 | 0 | 消滅 |
| 同 `Math.imul(` | 0 | 1 | 出現 |
| JS bundle 実行時間（参考値・複数 run の中央値） | 185.5〜198.8 ms（高負荷 run 482 ms） | 20.7〜20.9 ms（高負荷 run 28.9 ms） | **約 8.9〜9.6x**（静穏寄り run） |
| wasm target 実行時間（参考値） | 28.6〜64.9 ms（不安定） | 21.6〜24.8 ms | 1.2〜3.0x（ノイズ大） |
| CPU profile 自己時間: generated body | 76.0〜80.5% | 90.7〜91.8% | — |
| CPU profile 自己時間: GC | **11.8〜14.8%** | 上位カテゴリに出現せず | — |
| CPU profile 自己時間: idle | 5.1〜6.7% | 4.2〜4.7% | — |

生データ: `.local/phase20-a/synthetic/synthetic_results.json`、`.local/phase20-a/synthetic/profiles/hash_mix_default.cpuprofile` / `.summary.json`、`hash_mix_demand-i64.*`。`hash_mix` は Phase 19 の専用カーネルと同じ形（前回は JS 186.302→30.464 ms、0.164x）を本ランナーで再現したもので、傾向は一致する。

## 7. 実測 hotspot と分類

### 7.1 方法と限界

- Node.js `--cpu-prof` で `.cpuprofile` を取得し、`samples` / `timeDeltas` から**自己時間**を関数別・カテゴリ別に集計（`lib.mjs aggregateProfile`）。カテゴリは関数名と URL のヒューリスティック（`lib.mjs classifyHotspot`）で、`bigint` / `dataview` / `bounds_check` / `simd_helper` / `allocation` / `call` / `indirect_call` / `state_machine` / `gc` / `deopt` / `generated_body` / `runtime` / `other` / `idle` に分ける。
- **関数名による分類は証拠ではなく手がかりである。** 生成関数本体にインライン化された BigInt/DataView/境界検査は独立フレームにならない。そのため、profile のカテゴリ比に加えて、生成 JS のトークン数、CLI 適用数、生成物サイズ、checksum 一致を併記する。
- `hash_mix` は unminified JS bundle を profile した（`--bundle --no-minify`）。DuckDB の split ESM は既定の minify 出力を profile しているため、関数名がマングルされ、`generated_body` / `other` に寄りやすい。

### 7.2 hash_mix の実測

- default は `generated_body` の 1 関数（マングル名 `_M0FP34test7hashmix10chunk__0004f__0`）が 76.0〜80.5%、**`(garbage collector)` が 11.8〜14.8%**。BigInt 演算はこの本体にインライン化されており、独立の `bigint` フレームは観測されない。
- `demand-i64` では `BigInt` 6→0、`BigInt.asUintN(` 4→0、`Math.imul(` 0→1。profile は generated body 90.7〜91.8% に集中し、GC は上位カテゴリから消えた。実測時間も約 9 倍改善し、**BigInt 生成に伴う GC が JS 実行の主要コスト**であることを示す。
- SIMD helper / DataView / bounds_check / indirect_call / state_machine / deopt は `hash_mix` では発火しない（該当コードがない）。

### 7.3 DuckDB SQL の実測

**DuckDB SQL の CPU profile は取得できなかった。** 最初の SQL 実行はランナー側 DDL の型エラーで終了し、修正後の PASS 実行は 1 サンプル計測のみで `--cpu-prof` を付けていなかった。複数サンプル + profile 用の再実行は高負荷と時間のため打ち切ったため、`.local/phase20-a/duckdb/profiles/` の途中成果物は削除した。したがって DuckDB における `dataview` / `bounds_check` / `indirect_call` / `state_machine` / `gc` / `deopt` の自己時間比率は**未測定**であり、推測値をこの文書には書かない。取得する場合のコマンドは §10 に示す。

**SIMD helper の CPU profile も未取得**である。K1〜K4 は `tools/perf_compare/run.mjs` による実行時間・サイズ・checksum のみで、`simd_helper` の自己時間比率は測定していない。`hash_mix` の profile は §7.2 の通り。

## 8. 実測に基づく改善候補と期待効果

以下は「実測で確認した事実」と「未確認の期待」を分けて記す。期待効果は同一ホスト・静穏時の再測定で検証するまで採用判断に使わない。

| 候補 | 実測の根拠 | 期待効果（未確認を含む） | リスク・確認事項 |
|---|---|---|---|
| `demand-i64` の既定化、または JS ターゲットでの適用範囲拡大 | `hash_mix` で適用 7、BigInt 6→0、asUintN 4→0、GC 11.8〜14.8%→上位から消滅、JS 185.5〜198.8→20.7〜20.9 ms（約 8.9〜9.6x）。生成 `.mbt` は 50,862→50,776 B、JS 2,101→1,970 B | i64 の下位 32bit だけを観測する実アプリコード（ハッシュ、CRC、32bit 演算の i64 経由実装）で同種の改善。core4/K1〜K4 では Phase 19 実測の通り no_effect | DuckDB/unkernel での ON/OFF 比較は未実行。既定化は Phase 19 では実アプリ未確認のため opt-in のまま。real-app で適用数と速度を確認してから |
| BigInt 生成の削減（i64 全幅が必要な演算への一般化） | `hash_mix` default の GC 11.8〜14.8%。生成 JS の BigInt/asUintN トークン。BigInt は本体にインライン化 | i64 全幅を保つ必要があるコードでも、`asUintN` を毎命令ではなく最後に 1 回にまとめる、32bit ペアで表現する、などで割当て・GC を削減できる可能性 | 正しさ（符号拡張・wrap・trap 順序）の差分検証が必須。DuckDB profile で GC 比率が大きい場合のみ優先する |
| DataView / メモリアクセスの直接化 | **未測定**（DuckDB CPU profile 未取得）。参考: DuckDB の CLI 統計では `addr` 適用 683,538・`bce` 適用 54,701 に対し `bce:not-provable=2,183,584`、`addr:unproven=1,554,747` が残る | profile で `dataview` / `bounds_check` が自己時間の X% を占めるなら、BCE 強化や `*_unchecked` 化、DataView から typed array / 直接式への置換で X% の削減余地 | 未証明アクセスの unchecked 化は OOB trap 順序を変えるため不可。profile 比率を上限とする。まず §10 のコマンドで実測する |
| SIMD helper の削減 | K1〜K4 の wasm/JS 実行時間（高負荷参考値）と生成 wasm バイト。SIMD helper の profile は未取得 | Phase 19 の静穏時 K1〜K3 は wasm 1.84〜3.09x。ループ BCE と展開で縮小余地 | 高負荷値は採用しない。loadavg 低下後に K1〜K4 の CPU profile を取得して helper 比率を確認する |
| 間接呼び出し・状態機械の削減 | DuckDB の CLI 統計: direct_calls=92,068、indirect_calls=396,168（約 4.3 倍）、icall_promoted=0、icall_inlined=0。unkernel も direct 26,631 / indirect 67,899。CPU profile の比率は**未測定** | 間接呼び出しが自己時間の X% なら、昇格・インライン化・直接 call 化で X% の削減余地。DuckDB/unkernel とも間接呼び出しの静的数が多い | icall の昇格・インライン化はテーブル不変性・シグネチャ一致の証明が必要。profile の関数名がマングルされているため、まず未 minify 出力で対象を特定する |
| 割当て / GC の削減 | `hash_mix` の GC 11.8〜14.8%（default）。DuckDB profile の GC 比率は**未測定** | hash_mix では demand-i64 により GC が上位から消え約 9 倍。他の BigInt 多発コードでも同様の余地 | DuckDB は BigInt が Arrow 結果変換にも使われる。エンジン本体とホスト接着層の寄与を分離する必要 |
| deopt の削減 | DuckDB profile は**未取得**のため deopt フレームの有無は不明 | 観測された場合のみ該当関数の型安定化 | 観測されなければ候補にしない |

## 9. 実行コマンドと PASS / FAIL / 未実行

| コマンド | 結果 |
|---|---|
| `node tools/phase20/fixtures.mjs fetch` / `verify` | **PASS**（4 fixture すべて SHA-256・バイト数一致） |
| `node --test tools/phase20/phase20.test.mjs` | **PASS 12 / 12** |
| `node tools/phase20/transpile_probe.mjs sqlite3 --build-js` | **PASS**（transpile・MoonBit JS compile・split ESM まで） |
| `node tools/phase20/unkernel.mjs --out-dir .local/phase20-a/unkernel` | **PASS（transpile まで）**。起動は not_run（initrd 不在） |
| `node tools/phase20/unkernel_original.mjs .local/phase20-a/unkernel-original .local/phase20-a/unkernel-original/original_results.json --samples 3` | **PASS**（元 Wasm の参考値） |
| `node tools/phase20/synthetic.mjs --out-dir .local/phase20-a/synthetic --sets 3 --warmup 5 --iters 10 --profile` | **PASS**（32 records、checksum 一致。時間は高負荷参考値） |
| `node tools/phase20/duckdb.mjs --work-dir .local/phase20-a/duckdb --reuse-generated --iters 10 --warmup 1 --profile` | transpile **PASS**、MoonBit compile **PASS**、split **PASS**、サイズ取得 **PASS**。SQL は最初の run がランナー DDL の型エラーで FAIL、DDL 修正後の 1 sample run で **10/10 PASS**（`sql_results_local.json`）。複数 sample + profile の再実行は打ち切り（未完了） |
| `moon check --deny-warn` | **PASS**（79 tasks、0 warnings/errors） |

## 10. 未実行一覧・ブロッカー・再実行手順

### 10.1 未実行・未完了

| 項目 | 状態 | 理由・次の一手 |
|---|---|---|
| DuckDB SQL の複数サンプル定常時間 | 未完了 | 5 回反復 + profile の再実行を時間・負荷のため打ち切り。1 sample の PASS 値は §3.2 |
| DuckDB SQL の CPU profile（DataView / bounds check / indirect call / state machine / GC / deopt 分類） | 未取得 | 上記再実行時に `node --cpu-prof` を付ける。コマンドは下記 |
| DuckDB 公式 TPC-H（dbgen） | 未対応 | base bundle で `INSTALL tpch` が LinkError（`__indirect_function_table` の table import）。合成 lineitem に対する Q1/Q6 本文のみ PASS |
| DuckDB threads 版 | 未実行 | fixture の取得・SHA-256 検証のみ。transpile 以降は時間・ディスクの都合で未実施 |
| DuckDB browser lane / wasm target | 未実行 | Node single-process base のみ対象。browser host と wasm target は Phase 20 の範囲外 |
| unkernel 変換レーンの起動・シェル到達・決定的 workload・i64/memory 負荷・guest peak memory | 未実行（not_run） | 上流 release に `initrd.bin` が無く、`examples/unkernel_boot` が要求する。`guest/base/build.sh` は upstream 全体の clone と zig/guest ツールのビルドが必要で、今回実行していない。initrd を用意して `node tools/phase20/unkernel.mjs --initrd <initrd.bin>` |
| unkernel 変換レーンの native host ビルド時間・生成バイナリサイズ | 未実行 | initrd 不在のため起動しない。ビルドだけでも `tools/build_split_native` の大規模リンクが必要 |
| unkernel の JS/Node 変換レーン | 未実行 | `examples/unkernel_boot` は native ホストのみ。JS ホストは未整備 |
| SQLite Wasm の実行（SQL・起動・速度） | 未実行 | 公式 sqlite3.wasm の WASI/Emscripten インポート向けホスト ABI を Phase 20 では用意していない。transpile・MoonBit compile・split ESM ビルドまで PASS |
| K1〜K4 / hash_mix の静穏時再測定 | 未実施（高負荷参考値のみ） | 他エージェント停止後に下記コマンドを再実行し、`.local/phase20-a/synthetic*/` の JSON を差し替える |
| SIMD helper の CPU profile | 未取得 | K1〜K4 の JS bundle を `node --cpu-prof` で走らせる追加ランナーが必要 |
| CI pin（moon `0.1.20261207` / `0.1.20261218`、moonc rc2）での再実行 | 未実行 | 手元は `moon 0.1.20261126` / `moonc rc1`。DuckDB README の split ESM 検証済みコンパイラと異なる |
| `moon test --target all --release` 等のフルテスト | 未実行 | 今回の変更は `tools/phase20/` と docs のみで MoonBit 本体は未変更。`moon check --deny-warn` と node テストを実施 |

### 10.2 最終計測用コマンド（loadavg が下がった時点で再実行）

```sh
# 1) fixtures（再取得・検証）
node tools/phase20/fixtures.mjs fetch
node tools/phase20/fixtures.mjs verify

# 2) DuckDB: 既に generated/split があれば SQL と profile だけ再実行（約 3 分）
node tools/phase20/duckdb.mjs --work-dir .local/phase20-a/duckdb \
  --reuse-generated --reuse-split --skip-compress --iters 10 --warmup 1 --profile

# 2b) DuckDB をゼロから再現（transpile 約 8 分、compile 約 27 分、split 約 3 分、高負荷時）
node tools/phase20/duckdb.mjs --work-dir .local/phase20-a/duckdb-clean --iters 10 --warmup 1 --profile

# 3) hash_mix + core4/K1-K4（静穏時）
node tools/phase20/synthetic.mjs --out-dir .local/phase20-a/synthetic-clean \
  --sets 3 --warmup 5 --iters 10 --profile

# 4) unkernel-up 変換レーン（transpile のみ。起動は initrd が必要）
node tools/phase20/unkernel.mjs --out-dir .local/phase20-a/unkernel-clean
node tools/phase20/unkernel.mjs --out-dir .local/phase20-a/unkernel-boot --reuse-generated --initrd /path/to/initrd.bin

# 5) 参考: 元の upstream unkernel.wasm（公式 Node SDK）
node tools/phase20/unkernel_original.mjs .local/phase20-a/unkernel-original \
  .local/phase20-a/unkernel-original/original_results.json --samples 5

# 6) SQLite probe
node tools/phase20/transpile_probe.mjs sqlite3 --build-js --out-dir .local/phase20-a/probe/sqlite3-clean
```

### 10.3 ブロッカーと Parent への依頼

1. **unkernel の変換レーン起動**: `initrd.bin`（または最小 initramfs）の入手先・生成手順の確定が必要。上流 `pithings/unkernel` の `guest/base/build.sh` で `base.cpio` を作れる可能性があるが、未検証・大規模。入手できれば `tools/phase20/unkernel.mjs --initrd <path>` がそのまま `examples/unkernel_boot` をビルドして 3 回起動し、`phase20-ok` の shell 出力と `uname -a` を記録する（未テスト）。
2. **DuckDB SQL profile と複数サンプル**: 静穏時間帯に `duckdb.mjs --reuse-generated --reuse-split --skip-compress --iters 10 --warmup 1 --profile` を再実行。DataView/bounds/indirect call の分類はそこで得られる。現在の生データは 1 sample のみ。
3. **CI pin での再確認**: 手元 `moonc rc1` で SQL 10/10 PASS したが、README 検証済み `rc2` と CI の `phase18-integration` で同じ結果を確認するのが望ましい。CI では DuckDB SQL が PASS 済み（ワークフロー記載）。
4. **SIMD helper profile**: K1〜K4 の JS bundle を `--cpu-prof` で走らせる追加ランナーが未実装。Agent C 向けの比率は現時点で出せない。

## 11. 変更ファイルとコミット

- `4bd3768` feat(phase20): add real-world benchmark runners and fixture manifest
- `7d44cff` fix(phase20): fix synthetic lineitem DDL, plan detection and hash_mix token metrics
- 本文書 `docs/ssa/phase20-benchmark.md` は上記に続く docs コミットで追加（最終 SHA は `git log --oneline` を参照）。

変更ファイル: `tools/phase20/{README.md,fixtures.mjs,lib.mjs,duckdb.mjs,duckdb_sql_workload.mjs,unkernel.mjs,unkernel_original.mjs,transpile_probe.mjs,synthetic.mjs,hash_mix.wat,hash_mix_js_run.mjs,phase20.test.mjs}` と `docs/ssa/phase20-benchmark.md`。`.local/phase20-a/` は追跡外（`.git/info/exclude` の `.local/`）。`tools/perf_compare/`、`tools/phase19/`、`tools/duckdb_legacy_eh/`、`internal/` は未変更のため `parent-patch.diff` は不要（空）。
