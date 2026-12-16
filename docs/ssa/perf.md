# 性能測定計画（Phase 0）

Structured SSA 移行の前後で、マスタープロンプト §7 が要求する 6 指標を同一マシン・同一ツールチェーン・
同一入力・同一 release 条件で比較するための測定規約。Phase 0 の実測結果は [baseline.md](baseline.md) §2。

## 1. 指標

1. JS 主要 4 負荷（arith / branch / call / memory）の定常実行時間（元 Wasm 比と絶対値）
2. 起動時間（別プロセスで instantiate のみ。compile と instantiate を分離）
3. 生成コードサイズ（生成 `.mbt` 合計バイト、`.wasm` バイト、ファイル数、パッケージ数）
4. 変換時間（`cmd/main` の wall time。プロセス床 `--help` も測る）
5. 生成パッケージのビルド時間（`moon build --target wasm --release`）
6. ピークメモリ（`/usr/bin/time -v` の Maximum resident set size。変換時と生成ビルド時）

性能合否判定は wasm ターゲットのみ（「同一ターゲット内で比較」）。native / js / wasm-gc の性能は Phase 12 以降。

## 2. 目標と退行判定

- 目標: JS 主要 4 負荷で元 Wasm 比 **1.05 以下**（中央値）。
- 退行: 開始 SHA / 直前 main に対して**再現性のある 5% 超の退行**はマージ・既定化を保留して調査する。
  1 セットの外れ値では判定せず、3 セットすべての中央値が閾値を超える場合を「再現性あり」の候補とする。
- 測定ノイズを超える利点のない複雑な最適化は導入しない。
- 過去参考値（arithmetic 0.988 / branch 0.997 / call 1.002 / memory 1.088）は履歴参照であり、現行値として流用しない。

## 3. 比較対象

| ラベル | 定義 |
|---|---|
| `original` | 元 Wasm（変換前）。core4 は手書き Wasm |
| `base` | 直前 main / 開始 SHA（`git archive` で隔離展開し、そのソースから `cmd/main` を release ビルド） |
| `current` | 候補 worktree のスナップショット（build 関連の未コミット変更を含む。HEAD 固定も可） |

- base と current のビルド関連ソースが同一なら **control run** とし、current/base 比をノイズ床の実測に使う。
- `original` と `base/current` は別ランタイム形態（raw Wasm と生成パッケージ）なので、差の絶対値を
  「起動 10 倍」等と解釈する場合は内訳（instantiate と生成モジュール初期化）を分けて示す。

## 4. 入力（core4、凍結）

`tools/perf_compare/run.mjs` の 4 workload をバイト単位で凍結したもの。workload 定義と SHA-256 は
測定 harness（`.local/baseline/perf/lib/workloads.mjs`、Phase 0 のローカル実装）で自己検証する。
Phase 1 以降、harness をリポジトリ内へ移すかは Phase 12 で決定する。

## 5. 測定規約

- 定常実行: 1 セット = 別 Node.js プロセス。ウォームアップ 15 回 + 計測 30 回以上。最低 3 セット。
  セット内は順序を Latin-square で回転。中央値と p25/p75 を記録。短い処理は 10 ms 以上になるよう
  呼び出し回数を校正する（1 サンプルごとに仕事量を変えない）。
- 起動: サンプルごとに別プロセス。V8 の module compile と instantiate を分離して記録。
- 変換: `/usr/bin/time -v` で wall/CPU/最大 RSS。ウォームアップ 2 + 計測 10 回。
  プロセス起動の床（`cmd/main --help`）を併記し、小入力では優劣を判定しない。
- 生成ビルド: 毎回 `_build` を消して `moon build --target wasm --release` を 3 回。
- 変換・ビルドの最大 RSS は GNU time の「単一プロセスの最大 RSS」であり、プロセスツリー合計ではない。
- 環境記録: node/moon version、CPU、pin、loadavg、governor、測定開始/終了時刻。
  CPU pin（Linux `taskset`）と `loadmax` による静穏性チェックを行い、`--allow-busy` は受理 run では使わない。
- ノイズ床の実測（Phase 0 control run）: steady ±1.2%、startup ±5%、生成ビルド ±6%、サイズ 0%。

## 6. 判定手順

1. control run（base == current）でノイズ床を確認する。
2. 受理 run を 3 セット以上実行する。
3. steady は全 workload の中央値比 ≤ 1.05 を確認する。
4. base 比で 5% 超の再現性ある差があれば、原因候補（生成コード・Runtime 初期化・ビルド構成）を
   切り分けて報告し、マージ/既定化を保留する。
5. 測定に使った SHA・入力・結果 JSON・ログを保存する（削除しない）。

## 7. Phase 10 最適化と Phase 12 への引き継ぎ

- Phase 10 の `addr` は offset=0 の `@rt.mem_addr(addr, 0)`（checked アクセス、
  および BCE 証明済み offset）を `addr` に、offset>0 を `addr + offset` の
  即値式に置き換える。`bce` は range fact と初期メモリ下限で trap しないと
  証明できたアクセスのみ checked wrapper / `check_v128` / `check_bytes` を
  外し、`*_unchecked` や `@simd.*` への直接アドレス渡しにする。
  `load-fwd` / `store-elim` は SSA の load/store 命令数と生成コードの
  `rt.mem.*` 呼び出しを減らし、`licm` はループ内の不変整数/SIMD 式を
  `while true` の外へ出して反復回数分の評価を削る。
- 適用件数は `TranspileStats.ssa_simplify_applied` の
  `addr` / `bce` / `load-fwd` / `store-elim` / `licm` で観測できる
  （CLI サマリの `ssa_simplify=[...]` に 15 パスの固定順で出る。Phase 11 で `expr` を追加）。
  生成コードの静的計数（`@rt.mem_addr` / `check_v128` / `check_bytes` /
  `*_unchecked` / `i32.add` の出現数）は lower の Phase 10 golden と
  e2e S10 の 3 者比較で固定している。
- K1〜K4（S7 ベンチ）の実測値はこの Phase 10 では計測していない
  （性能目標「元 Wasm 比 1.05」の正式判定は Phase 12）。Phase 12 では
  `--ssa=on --ssa-simplify=all`（または `addr,bce,load-fwd,store-elim,licm`）
  と OFF を同一マシン・同一 release 条件で比較し、K1〜K4 の中央値・
  生成コードサイズ・命令数（`@rt.mem_addr` / `check_*` の削減数）を記録する。
  Phase 10 時点の最適化は OFF 既定のままなので、既定性能は変わらない
  （Phase 13 で SSA 経路の既定が全 15 規則 ON になった）。
- Phase 10 時点の静的計数（e2e S10 の生成 `chunk_000/funcs.mbt`、OFF→ON）:
  S-ADDR-pos `@rt.mem_addr` 1→0・119→102 bytes、S-ADDR-const-off 1→0・122→109 bytes、
  S-BCE-pos `load_i32`→`load_i32_unchecked`（境界検査 1→0）、
  S-LOAD-FWD-pos `rt.mem.load_i32` 1→0・`@rt.mem_addr` 2→1・180→130 bytes、
  S-STORE-ELIM-pos `rt.mem.store_i32` 2→1・`@rt.mem_addr` 3→2・270→196 bytes、
  S-LICM-pos `p_0 + p_0` を `while true` の外へ hoist。適用件数の合計は e2e
  `applied=[addr=4, bce=1, load-fwd=2, store-elim=1, licm=1]`（S10 16 ケース中）。
- 残件: P10-5 直接 call 化（同一 chunk・非 override 定義関数の
  `(rt.fn_sig_*[...])(rt, ...)` から直接呼び出しへ）と P10-6 `loop_store`
  再評価（Legacy `sink_loop_stores` 相当、Q15）は Phase 10 では実装せず、
  call オーバーヘッド（S7）とループ store の順序契約を計測・設計してから
  Phase 11/12 で扱う。


## 8. Phase 11 式復元（expr）と Phase 12 への引き継ぎ

- Phase 11 の `expr` は lower 時の式復元計画で、単一使用の純粋・非 trap 式を `let` から
  使用箇所の式へ畳む。SSA IR・dump・Verifier は変えず、Phase 11 時点では既定 OFF
  （Phase 13 で SSA 経路の既定 ON）。適用件数は
  `TranspileStats.ssa_simplify_applied` の `expr`（CLI サマリの `ssa_simplify=[...]` の
  15 番目）で観測できる。不適用理由は `expr:multi-use` / `cross-region` / `not-dominating` /
  `cost` / `depth` / `budget` / `licm-hoisted` / `trap` / `float-nan` / `memory` / `atomic` /
  `table` / `global` / `state` / `call`。構造 op / `BrIf` / `Drop` は候補収集の対象外で
  記録されない（`expr:control` / `expr:unsupported` は防御的分類で現行経路では到達しない）。
  `expr` の `applied` は計画した候補数であり、lower が実際に `let` を省くのは `needed`
  な値のみ。dead な純粋連鎖（`add`→`mul`→`drop`）では `expr` が計画件数を報告しても
  OFF/ON の生成コードが同一になり得る。
- 静的効果（whitebox lower テスト、生成 `chunk_000/funcs.mbt` の `let v_` 数と式の出現数）:
  - 単一使用の純粋連鎖 `(p0 * 5) + 7` は `let v_` 3→0（const + add + mul の 3 値展開）。
  - 複数使用 `v2 = p0 + p1; v2 * v2` は 2→1 let、`p0 + p1` の出現は 1 回のまま
    （複製なし）。
  - ノード cost 上限の二分木加算（8 引数、7 加算）は 7→1 let（外側 1 個は cost 超過で
    残し、内側 6 個を展開。深さ 4 以内で式は増えない）。
  - 深さ上限の unary 4 段連鎖は 4→1 let（深さ 5 の外側だけ残す）。
  - 240 文字超の v128 式（const 3 + xor 2 + extract）は 5→0 let（文字数ではなく
    cost 6 / depth 4 で展開）。
  - store/load を含む関数でも load/store は展開せず、store の値に使う純粋式だけを
    展開して store→load の順序を保つ（e2e S-EXPR-mem/load-multi の OFF/ON/engine 一致）。
  - e2e S11 の生成 `chunk_000/funcs.mbt` 静的計数（OFF→ON、`let v_` 数 / bytes）:
    S-EXPR-pos 4→0 / 141→77、S-EXPR-mem 3→1 / 212→180、S-EXPR-load-multi 4→2 / 253→221、
    S-EXPR-i64-store8 2→0 / 187→157（`(p_1 + p_2).to_int()`）、
    S-EXPR-trap-order 4→4 / 341→341（ON=OFF）、S-EXPR-multi-call 1→0 / 219→203、
    S-EXPR-call-once 6→3 / 296→248、S-EXPR-simd 6→0 / 432→336（描画式 240 文字超）、
    S-EXPR-atomic 1→1 / 126→126（ON=OFF）。S11 9 ケースの `expr` 適用合計は 20。
- Phase 12 では `--ssa=on --ssa-simplify=all`（`expr` を含む 15 規則）と OFF を同一マシン・
  同一 release 条件で比較し、K1〜K4 の中央値・生成コードサイズ・
  `let v_` 数・`@rt.mem_addr` / `check_*` の削減数と、式復元による一時変数削減の
  実行時間への寄与（式の深さ上限 4、ノード上限 12、関数予算 128 の妥当性）を記録する。
  重いタイミング計測はこの Phase 11 では行わず、静的指標と e2e の意味一致で確認する。
- 残件・リスク: 式復元は単一使用のみを展開するため、複数使用の共通部分式の再利用や
  ループ不変式の移動は CSE / LICM の責務のまま。`expr` + `licm` 同時有効時は LICM を
  優先する。Legacy の 240 文字判定は Phase 14 の Legacy 撤去まで残る（design §12.31 /
  legacy-paths.md §7）。

## 9. Phase 12 性能評価（S8 6 指標 × 4 ターゲット、受理 run・2026-12-16）

- **比較対象**: original = 入力の raw Wasm を Node v26.15.0 / V8 14.6 で実行（全ターゲット共通）。
  base = Phase 10 main `a8f45fe5e11a8e3cdcabf3931d52a7725d7b7220`（S8 基準 SHA は `489249d`。
  Phase 12 評価では直前 main の Phase 10 main を base とした）。
  current = `3ee4bc59fd9615529f96458b4734632eff64e18f`（PR #65 p11 マージ `b52fdd5` を含む
  Phase 12 ブランチ HEAD。P10-5/P10-6 は `6eda5dd`。docs のみの最終 commit が後続するが
  build 関連ソースは同一）。p11 の修正（`3a33579` の printer 優先順位・
  i64 store 値の括弧・`expr` reinterpret 分類）を含む。マージ前後で測定対象入力の生成統計・
  `.mbt` バイトは同一（`kernel` 50,021 B、`core_*` 42,408〜42,720 B）だったが、受理 run は
  マージ後 HEAD で再取得した。
- **環境**: Linux 7.0.0-44-generic x86_64 / 12th Gen Intel Core i9-12900H (20 threads) /
  governor `powersave` / `taskset -c 4` / Node `v26.15.0` (V8 14.6) / moon
  `0.1.20261207 (454d7df)` / moonc `v1.0.0-rc2+ca74ebe6d`。2026-12-16、受理 run は
  `--allow-busy` 不使用・1 分 loadavg が各段階で 3.0 未満（実測 1.2〜2.7）。
- **入力**（sha256 は `.local/s8/final/inputs/sha256.txt`）: core4（64/75/72/83 B、
  `core_arith` 9cc9123a… / `core_branch` 7e3369f8… / `core_call` aa29dd00… /
  `core_memory` 45dce92c…）、`kernel.wasm` 583 B（53e91854…）、SIMD spec 代表
  `simd_splat.0.wasm` 172 B（e574669d…）、`moonc_bulkprobe.wasm` 70,704 B（c0a79ae3…）、
  `moonc_realprobe.wasm` 422 B（0209be98…）。
- **生成設定**: current は全入力 `--ssa=on --ssa-strict --ssa-simplify=all`（15 規則）。
  base は core4/bulk/real が main 既定（Legacy、`--ssa` なし）、kernel/simd_splat は
  Legacy が SIMD を拒否するため `--ssa=on --ssa-strict --ssa-simplify=all`（Phase 10 の
  14 規則）を明示。base SSA-all の生成物は base の SSA 経路（14 規則）である。
- **受理データ**: `.local/s8/final/results/`（`core4-steady`, `kernels-steady`, `startup`,
  `transpile`, `build-size`, `control-core4`, `control-kernels`, `profile`, `transpile-p1fix`）。
  `summary-data.txt` は 15:15 時点のスナップショット（startup 再取得前）なので、正は各
  `results/*/summary.tsv` / `aggregate.json` とする。
  生データ JSON/TSV と環境 JSON は同ディレクトリに保存。control run は base=current（同一
  ソース・同一引数、1 セット）で別途実施（`work/s8-state-control-3ee4bc5.json`）。
  マージ前 `6eda5dd` の受理データは `results/superseded-6eda5dd/` に残す。

### 9.1 指標 1: 実行速度（steady）

**core4**（3 セット、warm-up 15 + 計測 30、n は original の 1 呼び出しが約 10 ms になるよう
校正。Node 対象は original/base/current を同一プロセスで順序回転、native は別プロセスで
original は Node）：

| target | arith (cur/orig) | branch | call | memory | 判定（cur/orig ≤ 1.05） |
|---|---:|---:|---:|---:|---|
| wasm | 1.000 | 0.896 | 0.998 | 0.998 | 全 PASS（current/base 0.997〜1.009） |
| wasm-gc | 1.001 | 0.851 | 0.999 | 1.000 | 全 PASS |
| js | 1.001 | 0.787 | 0.999 | 1.042 | 全 PASS |
| native | 0.746 | **1.726** | 0.750 | 0.999 | branch のみ FAIL（base も 1.725） |

- wasm ターゲットの core4 は全 workload で元 Wasm 比 ≤1.05（`perf.md` の wasm 判定）。
  current/base は 0.997〜1.009（P10-5/P10-6/printer 修正による退行なし）。
- native の branch は 1.726（base 1.725）で P10 以前からの既存差。native の arith/call は
  0.75 前後、memory は 0.999。js の branch/memory は base でも 1.135/0.792 等の差がある
  （JIT の分岐・配列最適化差）。
- 途中 1 回、native memory の current/base が 1.048・cur/orig 1.156 になったが、run 中の
  runnable 数が 12 にスパイクしており（他プロセスの干渉）、負荷が静穏な run を再取得して
  0.999 を採用した。受理 run の生データには各ケース前後の loadavg を記録している。

**K1〜K4（SIMD）**（3 セット、warm-up 15 + 計測 30、各サンプル約 40 ms に校正、
reps は variant ごとに校正し 1 呼び出しあたりへ正規化。original は全ターゲットで Node V8）：

| kernel | wasm cur/orig | wasm-gc cur/orig | js cur/orig | native cur/orig | 判定 |
|---|---:|---:|---:|---:|---|
| K1 i32x4.sum | 2.095 | 13.03 | 1665 | 1.423 | 全ターゲット未達 |
| K2 f32x4.axpy | 3.090 | 31.11 | 3860 | 1.925 | 全ターゲット未達 |
| K3 i32x4.dot | 1.943 | 11.73 | 2997 | 1.286 | 全ターゲット未達 |
| K4 v128.copy | 1.839 | 15.79 | 1178 | 1.154 | 全ターゲット未達 |

- current/base は 0.906〜1.046（native K2 の 0.906 は base 測定のぶれを含む。control run の
  1 セットでも native K2 0.859 / wasm K3 1.138 の ±14% のぶれが出ており、K1〜K4 の 5% 差は
  3 セット以上で判定する必要がある）。K1〜K4 の未達は base でも同様（Phase 10 の
  `bce=0`、ループ内 `check_v128` が残る）で、Phase 12 の P10-5/P10-6 は kernel に
  直接 call / 対象 store が無いため寄与しない。
- **プロファイル**（`results/profile/`）: 生成 native コード（`objdump -d`）は K2 で 16 B
  ごとに `movups`×2 + `mulps` + `addps` + `movups` の 1 ベクター反復に、`check_v128` 3 回と
  `mem_addr` の上限検査（`cmp $0x7ffe0010` 等）・ループ制御が付く。V8 TurboFan の original
  コード（`node --no-liftoff --print-wasm-code`）は同じ 16 B を 4 回展開し、明示的な
  境界検査なしで 5 命令×4 を流す。生成 wasm の `bce=0`（ループ入口の `p+16 <= end` を
  範囲解析が証明できない）ためループ内検査を消せず、native gcc -O2 も展開しない。
  ループ内チェックを手で除いた smoke（`exp_nocheck`、参考値・未採用）では native で
  K1 1.39 / K3 1.20 / K4 0.97 / K2 1.1〜2.3（ばらつき大）となり、K4 は 1.05 を下回り得るが
  K1/K2/K3 は未達のまま。V8 の 4 倍展開と範囲検査除去が残差。生成コードの静的計数は
  `kernel` で `check_v128` 7・`@rt.mem_addr` 6（base/current 同一）、`let v_` 109→74、
  `.mbt` 7,871→7,175 B（base SSA 14 規則→current SSA 15 規則、expr の寄与）。
- **結論**: 指標 1 は wasm core4 を除き未達（K1〜K4 は全 4 ターゲットで 1.05 超、native core4
  branch も 1.726）。Phase 12 の P10-5/P10-6 は core4 wasm の退行を解消し基準内に戻したが、
  K1〜K4 の残差はループ検査除去・展開という別課題として残る。

### 9.2 指標 2: 起動時間（別プロセス、30 サンプル、compile/instantiate 分離）

- original raw Wasm（Node V8）: core4 compile 0.070〜0.083 ms + instantiate 0.018〜0.019 ms
  = 0.089〜0.103 ms、kernel 0.104 + 0.024 = 0.128 ms。
- 生成 wasm: core4 compile 0.134〜0.136 + instantiate 0.228〜0.234（total 0.365〜0.374）、
  kernel 0.161 + 0.738〜0.741 = 0.907〜0.919 ms（`@boot.Module::new()` の初期化を含む）。
  wasm-gc: core4 total 0.249〜0.326、kernel 1.152〜1.161 ms。js: module load 0.667〜0.891 ms
  （core4）、1.147〜1.178 ms（kernel）。native: noop プロセス床 1.364 ms を引いた init
  コストは core4 −0.013〜0.199 ms（負や大きめの値は床差のノイズ）、kernel 0.537〜0.583 ms。
- base/current は概ね同等（core4 wasm 0.365〜0.374 で差 0.01 ms 以下、kernel wasm 0.919/0.907、
  wasm-gc kernel 1.152/1.161、native kernel 1.901/1.948）。個別には js core_call の load
  0.891→0.720、native core_call の init 0.062→0.684、wasm-gc core_call total 0.298→0.326
  のようなプロセス・JIT 揺らぎが出る。original 比は `docs/ssa/baseline.md` §2.2 の通り目標外
  （生成モジュールは `@boot.Module::new()` で Runtime/Host/関数登録/data 初期化を行うため
  処理内容が異なる）。**判定: base/current に再現性のある退行なし。**

### 9.3 指標 3: 生成コードサイズ

| 入力 | target | .mbt bytes | files | packages | 成果物 bytes（base→current） |
|---|---|---:|---:|---:|---|
| core_arith | wasm / wasm-gc / js / native | 42,362→42,408 | 6 | 3 | wasm 3,880→3,888 / wasm-gc 922→930 / js 4,212→4,177 / native 499,176→499,176 |
| core_branch | 同 | 42,501→42,720 | 6 | 3 | wasm 3,911→3,937 / wasm-gc 953→979 / js 4,426→4,413 / native 499,184 |
| core_call | 同 | 42,583→42,562 | 6 | 3 | wasm 4,029→4,024 / wasm-gc 994→991 / js 4,621→4,520 / native 499,320 |
| core_memory | 同 | 42,544→42,674 | 6 | 3 | wasm 4,134→4,165 / wasm-gc 1,200→1,229 / js 5,263→5,286 / native 499,240 |
| kernel | 同 | 50,717→50,021 | 6 | 3 | wasm 9,318→9,320 / wasm-gc 5,804→5,730 / js 28,461→27,985 / native 523,552 |
| simd_splat.0 | 4 targets（init runner） | 43,969→43,905 | 6 | 3 | 成果物サイズは init runner のため未測定（生成 `.mbt` のみ） |
| moonc_bulkprobe | 4 targets（init runner） | **948,106→1,726,346** | 10 | 7 | 未測定（`_build` 除外、生成 `.mbt` のみ） |
| moonc_realprobe | 同 | 44,924→48,588 | 6 | 3 | 未測定 |

- core4/kernel は `.mbt` −1.37〜+0.52%、生成物は −2.19〜+2.73%（core4 の wasm/wasm-gc は
  −0.30〜+2.73%、kernel の wasm/wasm-gc は −1.27〜+0.02%、js は −2.19〜+0.44%）、
  native 実行ファイルは同一（Runtime サイズ支配）。
- bulk は current SSA-all で `.mbt` が base Legacy の 1.82 倍（+82%）。base SSA-all の
  `.mbt`/成果物は未測定なので、SSA 化そのものと expr/Phase 12 の寄与は分離できていない
  （制約として明記）。生成 `.wasm` の original `.wasm` 比は core4 で約 50〜61 倍、kernel で
  約 16 倍（生成 wasm は Runtime を含むため元 Wasm のバイト数とは意味が異なる）。

### 9.4 指標 4: 変換時間・ピーク RSS（`cmd/main`、warm-up 2 + 計測 10、`/usr/bin/time -v`）

- `--help` 床: base-default 2.46 ms / base-ssa-all 4.15 ms / current-ssa-all 1.99 ms
  （RSS 2.5〜2.7 MiB）。core4・kernel・simd_splat・realprobe は wall 2.5〜4.3 ms で
  プロセス床支配のため優劣を判定しない。
- bulk（`moonc_bulkprobe`）: 受理 run 時点（修正前）は base-default（Legacy）wall 20.62 ms /
  RSS 8.2 MiB、base-ssa-all wall 196.50 ms / RSS 20.1 MiB、current-ssa-all wall 247.84 ms /
  RSS 20.0 MiB（current/base-ssa-all 1.261、+26.1%）。P10-5 の direct_callees 構築が
  関数ごとの O(F²) だったため chunk 単位に修正し（`3e421f0`）、同一 harness で再測定
  （`results/transpile-p1fix/`、warm-up 2 + 10 rep、各 run の loadavg 2.18〜2.28）:
  base-default wall 22.55 ms / RSS 8.24 MiB、base-ssa-all wall 199.99 ms / RSS 20.02 MiB、
  current-ssa-all wall 230.56 ms / RSS 19.99 MiB。current/base-ssa-all は 1.153（+15.3%）、
  current/base-default は 10.2 倍（モード差）、CPU 時間は base-ssa 0.190 s → current 0.220 s。
- 小入力の RSS は base 3.1〜3.5 MiB → current 3.3〜3.6 MiB（生成ソースの一時データ増）。
  bulk の RSS は base-default 8.2 MiB → SSA 20 MiB（SSA 経路の IR/統計保持）。
- **所見**: bulk の変換時間は P1 修正後も base SSA-all 比 +15.3%（base default 比では約
  10 倍、モード差）で 5% 超。修正前の +51.3 ms のうち約 23 ms は P10-5 の O(F²) map 構築が
  占めていた（レビュー実測。修正後の再測定で +51.3→+30.6 ms と約 20.7 ms 縮小し、base の
  再測定変動 +3.5 ms を含む）。残る +30.6 ms は P10-6 の loop_store 計画、Phase 11 の
  expr 計画、15 規則化、SSA 経路自体のコストを含むが、個別寄与は未分離。5% 超の退行として
  記録し、既定化前に調査が必要（P10-5 の直接 call 化・P10-6 の計画は小入力で床支配）。

### 9.5 指標 5: 生成ビルド時間（`_build` 削除 3 rep、`moon build --target <t> --release`）

- core4/kernel/simd_splat/realprobe: current/base は 0.89〜1.12（native の core4/kernel は
  1.5〜1.7 s で ±10% のプロセス・コンパイル揺らぎ、wasm/wasm-gc/js は 83〜102 ms）。
  **core_call/wasm は 91.27→102.24 ms（+12.0%、3 rep すべて遅い）** で 5% 超監視対象。
  他の core4/kernel は有意な退行なし。
- bulk: base→current は wasm 453.1→628.7 ms（1.388）、wasm-gc 444.9→625.5 ms（1.406）、
  js 444.1→624.0 ms（1.405）、native 1,980.6→2,142.9 ms（1.082）。RSS は wasm/wasm-gc/js
  58.9〜59.4→65.9〜67.3 MiB、native 59.0→65.9 MiB。生成 `.mbt` の +82% がビルド時間・
  RSS に反映している。base SSA-all のビルドは未測定のため、SSA 化と Phase 11/12 の
  寄与は分離できていない。
- **所見**: core4/kernel は core_call/wasm の +12.0% を除き退行なし、bulk は 5% 超の退行
  （+39〜41%、native +8%）。
  既定化前に SSA 経路の生成コード量（一時変数・式展開）とビルド時間の調査が必要。

### 9.6 指標 6: ピークメモリ（単一プロセス最大 RSS、`/usr/bin/time -v`）

- 変換時: core4 3.1→3.3 MiB、kernel 3.5→3.6 MiB、simd_splat 3.2→3.3 MiB、realprobe
  3.4→3.5 MiB、bulk は上記の通り base-default 8.2 MiB / base-ssa-all 20.1 MiB /
  current-ssa-all 20.0 MiB。current/base-ssa-all は同等（-0.5%）。
- ビルド時: core4 は wasm 45.9 / wasm-gc 40.6 / js 39.8 / native 44.9 MiB 前後で
  base/current 差なし。kernel も同様。bulk は wasm/wasm-gc/js 58.9〜59.4→65.9〜67.3 MiB
  （+11〜14%）、native 59.0→65.9 MiB（+12%）。5% 超の増加は bulk の生成ソース増に伴う。
- `Maximum resident set size` は単一プロセス最大であり、プロセスツリー合計ではない。

### 9.7 control run とノイズ床

- control run（base=current=`3ee4bc5`、同一引数、1 セット、他は受理 run と同条件）:
  core4 の current/base は 0.9868〜1.0073（中央値 0.9996、±1.3%）、K1〜K4 は
  0.8585〜1.1381（中央値 1.0027）。K1〜K4 は 1 セットでは native K2 0.859 / wasm K3 1.138
  の外れ値が出るため、5% 判定は 3 セット以上の受理 run で行う。受理 kernels run の
  current/base は 0.906〜1.046 で、5% 超の再現性ある退行は見られない（native K2 の 0.906 は
  base のぶれを含む）。
- ノイズ床は「steady ±1.2%（Phase 0）」より K1〜K4 で大きい。loadavg は各ケース前後で
  記録し、run 中に runnable 数がスパイクした場合は受理 run を再取得した。

### 9.8 判定・未達・未実施

- **指標 1**: wasm core4 は合格（current/orig 0.896〜1.000）。K1〜K4 は全 4 ターゲット
  未達（wasm 1.84〜3.09、native 1.15〜1.93、wasm-gc 11.7〜31.1、js 1,178〜3,860 倍）。
  native core4 branch も 1.726 で未達。Phase 12 の P10-5/P10-6 は core4 の call/memory
  退行を改善（6eda5dd 以前の smoke で call 1.62→1.00、memory 14.9→0.78→base 同等）したが、
  K1〜K4 の残差は未解消。
- **指標 2〜6**: base/current 比較では起動・core4/kernel のサイズ・ピークメモリは概ね
  ノイズ内だが、core_call/wasm のビルド時間は 91.3→102.2 ms（+12.0%）で 5% 超監視対象。
  bulk の変換時間（base SSA-all 比 +15.3%、P1 修正後）、サイズ（base Legacy 比 +82%）、
  ビルド時間（+39〜41%、native +8%）は 5% 超の退行として記録し、既定化前に調査を要する。
  （2026-12-16 追記: S8 は未達のまま、ユーザー判断「未達でも良い」により Phase 13 の
  strict SSA 既定化を実施。S8 を合格扱いにはしない。）
  original 比は指標 2〜6 では定義できない/目標外（`docs/ssa/baseline.md` §2.2、
  `docs/simd/s8.md` §3.3）。
- **未実施・限界**: (1) K1〜K4 のループ検査除去・展開の実装（今回の Phase 12 では未実装）、
  (2) base SSA-all の bulk ビルド・サイズ比較（変換時間のみ取得）、(3) wasm/wasm-gc/js の
  startup の `__lazy` 分離（wasm は Phase 0 harness の方式があるが今回は full instantiate を
  測定）、(4) wasm-gc/js の K1〜K4 の runtime 自体の差（moonrun / BigInt エミュレーション）と
  wasm2moon 生成コードの差の分離、(5) 他エージェント・デスクトップ負荷の完全な排除
  （loadavg 記録と再取得で対応、CPU 圧力は 0〜0.2 を確認）、(6) `moon prove` は 48 goals
  成功（uv で z3-solver 5.5.0.0 を導入。ローカル既定 PATH には Z3 が無かった）。
- **再現**: `.local/s8/final/README.md` にコマンド、`.local/s8/final/results/` に生データ。
  e2e は 306 cases / 2,868 cells / self-check 1,326、`moon check --deny-warn`、
  `moon test --target wasm` 1,271、`moon prove` 48 goals を受理 run と同じ HEAD で確認。
