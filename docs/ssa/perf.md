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
  （CLI サマリの `ssa_simplify=[...]` に 14 パスの固定順で出る）。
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
