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
  Phase 10 の最適化は OFF 既定のままなので、既定性能は変わらない。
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
  使用箇所の式へ畳む。SSA IR・dump・Verifier は変えず、既定 OFF。適用件数は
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
