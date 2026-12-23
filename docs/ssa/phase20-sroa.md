# Phase 20 D: Trap-safe Shadow-Stack SROA — 安全条件・段階設計・検証

- 担当: Agent D（Trap-safe Shadow-Stack SROA）
- BASE: `3a6ad82bd97108cebaa1b2e99df7f8ed7414fb09`（Phase 19 選択統合後）
- 作業 worktree: `.worktrees/p20-d`（branch `feat/phase20-d-trap-sroa`）
- 参照: `docs/ssa/phase19-selection.md` §3、PR #98 コメント
  （`f5d1850c0938d4005473718695c385cc68f31045`）
- 環境: macOS arm64 / Node `v26.15.1`（V8 `14.6`）/ wat2wasm（wabt）/ moon 同梱版

## 0. 結論（採否）

**変換（IR 書き換え）は一切マージしない。** 採用したのは次の 4 点:

1. **安全条件の設計と文書化**（本書）。
2. **D1 独立解析**（`internal/ssa_pass/phase20_sroa_analysis.mbt` の
   `analyze_sroa_d1`）。IR を変更せず、`PassConfig` / CLI / `simplify` /
   lowering には**配線しない**。安全と証明できた store→load 転送候補だけを
   列挙し、危険な形は理由付きで拒否する解析基盤。
3. **回帰テスト**（`internal/ssa_pass/phase20_sroa_regression_wbtest.mbt`、
   `phase20_sroa_analysis_wbtest.mbt`）。#98 alias-mem の wrap 反例、
   stack-sroa の区間内 trap store 削除、独立 SROA の `mem[0]=2→1` を固定。
4. **固定 seed の differential harness**（`tools/phase20_sroa/`）。
   元 Wasm/V8・BASE・candidate を戻り値・trap・trap 後メモリ・globals・
   imported host 副作用で比較し、失敗 seed 保存と縮小を行う。

| 段階 | 内容 | 採否 | 理由 |
|---|---|---|---|
| D1 | store→load forwarding（元 store 保持、load の非 trap と同一実効アドレス証明） | **解析のみ採用、変換は未配線** | 安全条件は明確だが、BASE の `load-fwd` に対する増分効果と SROA 統合時の安全性を独立に示せない。解析 API とテストで条件を固定 |
| D2 | 重複 load 削減（先行 load 成功が後続の安全を証明できる場合のみ） | **不採用（設計のみ）** | 先行 load が必ず実行・保持され、後続と同じ実効アドレス・幅で、間に書き込み/制御/例外がない証明が必要。BASE の `load→load` forwarding と重複し、増分の安全性を独立に示せない |
| D3 | 局所 store elimination（後続完全上書きが必ず実行、間の観測点/trap/escape なし） | **不採用（設計のみ）** | 両 store の must-not-trap、上書きの must-execute、trap 時メモリの保存が必要。BASE `store-elim` は BCE/先行 load ガードで保守的に実装済みで、SROA 由来の拡張は #98 で trap 時メモリ改変を実測 |
| D4 | frame slot promotion | **不採用（設計のみ）** | D1–D3 の効果と安全性が十分に独立証明できない。Phase 19 の独立 SROA 候補は区間内 OOB load 後の中間 store 削除で `mem[0]=2→1` を実測しており、同種の穴を残す |

この判断は「最適化が不要」ではなく、**trap 後もホストがメモリを観測できる
Wasm の意味論に対して、独立に証明できない書き換えをマージしない**という
Phase 19 の方針を継続するものです。

## 1. 問題設定: trap 後メモリは観測可能である

Wasm の trap（OOB memory access、整数除算のゼロ除算/オーバーフロー、
`unreachable` 等）は、それまでに実行された store を**巻き戻さない**。
ホスト（JS）は trap を catch した後、export された memory や mutable global、
imported function の呼び出し回数・引数・副作用をそのまま観測できる。
したがって最適化の正しさは「正常終了時の戻り値一致」では足りず、少なくとも
次のすべてを保存しなければならない:

1. 各 trap の**有無・種類・発生位置（順序）**。
2. 各 trap の**直前までに実行された store の可視性**（trap 時点のメモリ内容）。
3. 正常終了時の戻り値、globals、memory 全体。
4. imported/host function の呼び出し回数・順序・引数・ホストが行うメモリ改変。
5. 途中の任意の**観測点**（load、host 呼び出し、memory.grow/size、bulk op、
   trap、return/br 等）におけるメモリ状態。

Phase 19 の反例はいずれも 1 または 2 の違反でした:

- #98 `alias-mem`: `i32.add` の mod 2^32 wrap と `memarg.offset` の**非 wrap**
  加算を同じものとして畳み、trap するはずの load を消した（trap 消去）。
- #98 `stack-sroa`: 区間内の OOB load で trap する前に削除した中間 store が
  trap 後に観測できず、`mem[0]` が変わった。
- 独立 SROA 候補: `base+0` に 1, 2 を store、`base+65536` の OOB load で trap、
  その後 `base+0` に 3 を store。元 Wasm は trap 後 `mem[0]=2`、候補は `1`。

### 1.1 アドレス算術の区別（最重要）

Wasm の実効アドレスは

```
effective = (base i32) +wrap (i32.add/sub の定数列)   // mod 2^32
            +u32 memarg.offset                        // 非 wrap の u32 加算
```

であり、**途中の `i32.add` は wrap するが、`memarg.offset` の加算は wrap せず、
2^32 以上なら OOB trap になる**。両者を `(base, disp)` の mod 2^32 でまとめて
比較すると、`(p-1) +u32 1` と `p +u32 0` を同一視してしまう。p=0 では前者が
`0xffffffff + 1 = 0x100000000` で trap するが後者は成功する。これが #98 の穴。

安全な扱いは次の二段階:

- **exact match**: 同じ base ValueId・同じ `i32.add/sub` 定数和（mod 2^32）・
  同じ `memarg.offset`（u32）・同じ幅/種別。演算列が同一なので範囲事実なしで
  同一実効アドレス・同一 trap 挙動。
- **normalized match**: 両アクセスについて、`base` の範囲事実 `[umin, umax]` と
  符号付き `i32` 定数和 `acc`、u32 `offset`、幅 `width` に対して
  `umin + acc >= 0` かつ `umax + acc + offset + width <= 0x7FFFFFF0` を
  UInt64/Int64 で証明できた場合だけ、`base + acc + offset` を厳密な実効アドレスと
  して比較する。`acc` の途中 wrap は最終値がこの範囲なら消える（mod 2^32 加算の
  結合性）が、`offset` の非 wrap 加算はこの上界に必ず含める。
  定数アドレスは `base = -1` として実効値を同様に上界検証する。
  証明できなければ normalized match を拒否する（`sroa-d1:wrap-unproven`）。

`phase10_mem_disjoint`（BASE）は同じ base/定数アドレス、非負 offset、
`umax + offset + width <= 0x7FFFFFF0` の no-wrap、区間非交差を要求しており、
この穴を持たない。

## 2. 安全条件（D1–D4 共通の証明義務）

以下を **R1–R12** とする。D1–D4 の各変換は、自身に関係するすべての条件を
独立に証明できた場合だけ許可される。

### R1. Frame identification（フレーム基底の同定）

- 名前（`$sp` 等）やヒューリスティクスに依存しない。SSA の def-use と範囲事実から:
  - **masked parameter base**: `base = p & M`（M は定数マスク）で
    `RangeAnalysis` が `umax(base) <= M` を証明できるもの。ただし
    `base + delta` の no-wrap は別途 R2 で証明する（`p & 0xfff0` でも `base-4` は
    p=0 で wrap し得る）。
  - **SP global base**: 関数内で `global.set g, i32.add/sub(global.get g, const)`
    の read-modify-write がある i32 global g を SP とみなし、最初の `global.set g`
    より前の `global.get g` 出力（およびその `local.tee` 別名・定数加減派生）を
    基底とする。`global.get` 出力ごとに独立した基底とし、call/制御を跨いで
    統合しない。
- 単一 Region・単一基底の直線区間だけを対象にする。複数基底、未知基底、
  フレーム未同定は変換しない。
- SP 更新そのものは削除・移動しない。

### R2. Pointer provenance（ポインタ由来）

- アドレスは基底から `i32.add/sub` の**定数**連鎖と `local.tee` だけで導出された
  ものに限る。`i64`/浮動小数点/bitcast/load 結果/未知 global/未知 local を
  含むアドレスは provenance なしとして拒否する。
- `i32.add/sub` の wrap と `memarg.offset` の非 wrap 加算を別々に保持する（§1.1）。
- アドレス値が `0x7FFFFFF0` を超える可能性、u32 オーバーフロー、負の符号付き
  変位の no-wrap 未証明は安全側に拒否する。
- 異なる基底は、同じ値であることを SSA 値または定数事実で証明できない限り
  may-alias として扱う。

### R3. Escape analysis（エスケープ）

- 基底・派生値（address、`i32.add/sub const`、`local.tee` の連鎖）が次の
  以外で使われたら、その基底に関する変換をすべて拒否する:
  - load/store（load lane/store lane 含む）の **address operand**
  - `i32.add/sub` の定数との演算
  - `local.tee` の入力、`drop`
- call / call_indirect の引数、store の値、select、block/loop 引数、return/br 引数、
  throw、非 SP 更新の `global.set`、未知の演算はエスケープ。
- imported function / host reentry は**常に barrier**（呼び出しがポインタを保持して
  後でメモリを書き換え得るため）。call の有無にかかわらず、call を跨ぐ転送・
  削除は行わない。
- 共有メモリ・atomic・threads・複数メモリ・未知の memory model は対象外。

### R4. Exact byte interval（正確なバイト区間）

- 各アクセスのスロットは `(canonical base, start, width)`。`start` は
  `i32.add/sub` の符号付き定数和と `memarg.offset` の非 wrap 加算を R2 の
  no-wrap 証明付きで評価したもの。
- 幅・種別は i32/i64/f32/f64 のフル幅同一組のみ。部分幅 store
  （store8/16/32）→フル幅 load、符号拡張の異なる load、v128/lane は対象外。
- 同一基底で区間が重なるが同一でないもの（部分重複・幅違い・隣接以外の重なり）は
  両方とも昇格・転送対象にしない（`partial-overlap` / `width-mismatch`）。
- `start + width` が 32bit アドレス空間・現在のメモリ下限を超え得る場合は
  trap 可能として扱う。

### R5. May/must alias

- **must-alias**: 同一正規化基底 + 同一実効開始位置 + 同一幅/種別。
  exact match（同一演算列）または no-wrap 証明付き normalized match のみ。
- **must-disjoint**: 同一基底 + 両アクセスの no-wrap 証明 + バイト区間非交差。
  それ以外は may-alias。
- **may-alias**: 異なる基底（定数で同一と証明できない限り）、未証明アドレス、
  部分重複、幅違い、未知ポインタ。may-alias の store は pending を破棄する。
- 範囲事実は上界のみ（ループ合流・未知は ⊤）。「証明できない」は必ず
  「may-alias / may-trap」へ倒す。

### R6. Must-execute（必ず実行される）

- 変換対象は単一 Region 内の直線区間。`Block` / `Loop` / `If` / `LegacyTry` /
  `br` / `br_table` / `return` / `throw` は区間境界。ループ運搬スロットは
  昇格しない。
- D3 の上書き store は、削除する store の後、すべての経路で観測点・例外出口より
  前に必ず実行されると証明できなければならない。分岐・早期 return・trap で
  上書きに到達しない可能性があれば削除しない。
- D2 の先行 load（ガード）は後続 load を支配し、かつ削除されない（保持される）こと。

### R7. Must-not-trap（trap しない証明）

- **D1（store 保持）**: 元 store は残すので store の trap は保存される。後続 load を
  store 値に置換するには、load が trap しないことと同一実効アドレスを証明する。
  store と load が同一実効アドレス・同一幅で、store が成功して到達したなら、
  メモリは縮小せず（`memory.grow` は拡張のみ）、同じ範囲が存在するので load は
  trap しない。したがって「同一実効アドレス + 同一幅」の証明が非 trap 証明を兼ねる。
  store が trap し得る場合でも、load に到達するのは store が成功した場合だけ。
- **D2（load→load）**: 先行 load が成功して到達したなら後続の同一実効アドレス・
  同一幅 load は trap しない。先行 load 自体は保持する（trap を消さない）。
- **D3（store elimination）**: 削除する store と上書き store の**両方**が
  must-not-trap であること。BCE は `mem_bce_provable`（`RangeAnalysis` の
  `umax` + u32 offset + width <= `mem_min_pages * 65536`、`0 < min_pages <= 32767`）
  または先行 load（幅 >= 対象幅、同一アドレス）によるガードで証明する。
  上書き側が trap し得る場合、trap 時点で旧 store のバイトが見えるため削除不可。
- trap し得る演算・未知の trap を跨いで store を削除・移動しない。
  trap を新たに追加する変換もしない。

### R8. Memory observation point / store visibility

- 観測点: 任意の load / load lane（未使用でも）、`memory.size`、`memory.grow`、
  atomic load、bulk memory op、call / call_indirect / host reentry（ホストは
  exported memory を読み得る）、trap（例外出口）、return / br / throw、
  未知の effect。
- 各観測点で、元 Wasm のその時点のメモリ内容と一致しなければならない。
- store の可視性: 実行された store は、後続のすべての観測点および例外出口で
  可視でなければならない。ただし「上書き store が観測点・trap・exit より前に
  必ず実行され、旧 store の全バイトを完全に上書きし、両 store が非 trap」と
  証明できた場合だけ、旧 store を観測前に消せる（D3）。途中に trap し得る
  演算・call・load・未知アクセスがある場合は、その直前の store を保持する。
- load はメモリを変更しないが、保守的に D1 の pending は load で維持しつつ、
  load を跨ぐ別 store は barrier とする（実装では別 store で pending を破棄）。

### R9. Exceptional exit（例外出口）

- trap の有無・種類・発生位置の順序を保存する。trap を消す・別の trap に
  変える・新たに trap させる変換は禁止。
- trap 時点のメモリ・globals・host 副作用を保存する。区間内で trap し得る
  演算より前に実行された store は、その trap 時点で可視でなければならない。
- `unreachable`・除算/剰余のゼロ/オーバーフロー・OOB load/store・
  `memory.grow` の失敗（trap ではない）・bulk op の OOB を区別する。

### R10. Memory model

- 単一の非共有 memory 0 を前提。shared memory・atomic・threads・memory64・
  multi-memory は対象外（安全側に拒否）。`analyze_sroa_d1` は `MemPlanInfo` に
  共有フラグが無いため `shared : Bool` を必須引数で受け取り、true なら
  `sroa-d1:shared-memory` で全候補を拒否する。
- `memory.grow` はサイズを増やすだけで縮小しないため、モジュール初期
  `mem_min_pages` は関数実行中の有効な下限。ただし grow は
  `memory.size` の値とバッファ再確保を変え、ホスト観測点にもなるため barrier。
- `memory.copy` / `memory.fill` / `memory.init` / `data.drop` は内容・サイズに
  触れ得るため barrier。`MemorySize` も透過扱いしない。

### R11. Unsupported constructs（安全側に倒す）

unknown CF、例外処理（LegacyTry/throw/rethrow）、tail call、imported/escaped
pointer、部分重複、部分幅、未知の memory model、未知の effect、アドレス
オーバーフロー、no-wrap 未証明、trap 未証明はすべて拒否する。
拒否は `sroa-d1:*` の理由キーとして残す。

### R12. Analysis soundness

- `RangeAnalysis` は上界のみを返す独立解析で、ループ・分岐合流は保守的に ⊤。
  ここでの証明は「上界が成り立つなら安全」という十分条件であり、解析が
  ⊤ を返した場合は必ず拒否側に倒れる。
- 解析が返す候補はあくまで候補であり、D1 解析は IR を変更しない。
  **解析の健全性と、コンパイラ全体（lowering/runtime 含む）の正当性は別物**で、
  本書はコンパイラ全体の正当性を主張しない。

## 3. 段階設計（D1–D4）

### D1. store→load forwarding（元 store 保持）

- 対象: 単一 Region の直線区間で、store S の後に透過演算だけを挟んで load L が
  あり、S が保持される形。
- 条件: R1–R12。特に同一実効アドレス（exact または no-wrap normalized）と
  同一幅/種別、S と L の間に別 store / call / grow / bulk / 制御 / trap 演算 /
  load がないこと（実装は load を pending 維持、別 store で clear）、
  基底が escape していないこと。
- 非 trap: S が成功して到達したなら L は同一アドレス・幅なので trap しない。
  S 自体は残るので S の trap は保存される。
- 採用状況: `analyze_sroa_d1`（解析のみ）を実装。**変換・配線はしない**。
  理由: (a) BASE の `load-fwd` は同一 SSA アドレス・同一 offset で既に安全に
  転送しており、D1 の増分は主に no-wrap 正規化と frame 由来の別表現だが、
  SROA 統合時の frame 同定・escape・trap 保存を独立に検証し切れていない。
  (b) 解析結果を IR に適用する経路は共通 `PassConfig`/CLI/lowering の変更が
  必要で Parent 管理のため配線しない。(c) 危険な mod 2^32 畳み込みは
  `wrap-unproven` として拒否されることをテストで固定した。

### D2. 重複 load 削減

- 条件: 先行 load L1 が後続 load L2 を支配し（must-execute）、L1 が保持され、
  同一実効アドレス・同一幅/種別、間に書き込み・call・grow・制御・trap なし。
  L1 の成功到達が L2 の非 trap を証明する（メモリ非縮小）。
- 採用状況: **不採用（設計のみ）**。BASE の load→load forwarding と重複し、
  SROA 由来の増分（異なる SSA 表現の同一アドレス）の安全性・効果を独立に
  示せない。ガード load が DCE 等で消されないことの保証も必要。

### D3. 局所 store elimination

- 条件: 削除対象 store A の後に上書き store B が must-execute で、
  B が A の全バイトを完全上書き（同一基底・同一開始・`width(B) >= width(A)`）、
  A・B とも must-not-trap、間に観測点・trap し得る演算・call・escape・制御なし。
- 採用状況: **不採用（設計のみ）**。BASE `store-elim` は BCE/先行 load ガードで
  trap 安全な場合だけ削除し、trap し得る store は pending を flush する。
  SROA の frame slot に対する追加削除は、#98 の区間内 trap store 削除と同じ穴を
  生みやすい。

### D4. frame slot promotion

- 条件: R1–R12 をすべて満たし、D1–D3 の効果と安全性が十分に独立証明できること。
  フレーム同定・単一基底・escape 解析・slot 区間の非重複・SP 更新の保持・
  途中 trap 時の書き戻し・制御境界での flush が必要。
- 採用状況: **不採用（設計のみ）**。Phase 19 の独立 SROA 候補は区間内 OOB load で
  trap する前に削除した中間 store が trap 後メモリから消え、`mem[0]=2→1` を
  実測した。本書の条件を満たす実装でも、trap 時書き戻しと途中観測点の扱いを
  独立に証明できていないためマージしない。

## 4. 実装した D1 独立解析

`internal/ssa_pass/phase20_sroa_analysis.mbt`:

- `pub fn analyze_sroa_d1(f : @ssa.Func, info : MemPlanInfo, shared : Bool) -> SroaD1Analysis`
  - `MemPlanInfo` には共有メモリのフラグが無いため、`shared` を必須引数として
    明示的に受け取る。`shared == true` なら `sroa-d1:shared-memory` で全候補を
    拒否する（atomic/同期・ホスト再入の意味論を安全に扱えないため）。
- `SroaD1Analysis { forwards : Array[SroaD1Forward], rejected : Array[(String, Int32)] }`
- `SroaD1Forward { load_pos, store_pos, value, width, base, disp, no_wrap }`

動作:

- `shared == true` なら `sroa-d1:shared-memory` で全候補を拒否（`has_memory` の
  有無より優先）。`info.has_memory == false` なら `sroa-d1:unknown-memory-model`
  で全体拒否。
- 全メモリアクセスの address から `i32.add/sub const` と `local.tee` を剥がし、
  派生値集合を作る。派生値が許可された使われ方（address、add/sub const、
  local.tee、drop）以外（call 引数、store 値、term 引数、select 等）に現れれば
  `sroa-d1:escaped-base` で全体拒否。
- Region ごとに直線走査。store は pending を clear して 1 件記録。load は pending の
  store と比較し:
  - 同一実効アドレス + 互換幅 → `forwards` に追加。
  - 同一実効アドレス + 非互換幅 → `sroa-d1:width-mismatch`。
  - mod 2^32 の和だけ一致し no-wrap 未証明 → `sroa-d1:wrap-unproven`。
  - それ以外で may-overlap → `sroa-d1:partial-overlap`。
- `phase10_op_transparent` でない演算（load を含む）、制御境界、別 store は
  pending を破棄する barrier。trap し得る純粋演算も透過でないため barrier。
- **IR は変更しない**。`PassConfig` / `simplify` / CLI / lowering への参照はない。
  `pkg.generated.mbti` には解析 API の追加だけが現れる。

テスト（`phase20_sroa_analysis_wbtest.mbt`、9 件）:

- exact match（範囲事実なし）で候補 1 件。
- masked base で `store [v2 offset=4]` と `load [(v2+4) offset=0]` が no-wrap
  正規化で一致（`disp=4`）。
- #98 wrap 反例は候補 0・`wrap-unproven >= 1`。
- store8→load32 は `width-mismatch`、`v2+0` store→`v2+2` load は
  `partial-overlap`。
- call 引数へ escape → `escaped-base`、escape しない call も barrier。
- 未知 memory model は全体拒否、解析の純粋性・決定性。
- `shared = true` では非共有なら候補になる store→load でも候補 0 件・
  `sroa-d1:shared-memory` 1 件（`has_memory` が false でも同じ）。

## 5. Differential harness（`tools/phase20_sroa/`）

### 5.1 比較対象と観測チャネル

- **oracle**: 生成した元 Wasm を Node の `WebAssembly`（V8）で実行。
- **BASE**: BASE commit `3a6ad82...` を git archive からビルドした native CLI
  （既定引数）。`--base-cli` で差し替え可。
- **candidate**: 現行 worktree の native CLI（既定引数）または `--candidate-cli` +
  `--candidate-args` で任意の候補（将来の SROA 候補、#98 の危険候補等）。
- 各実行で fresh instance / fresh generated Module を作り、次を比較:
  - `trap`（有無 + 正規化 kind）、`return`（i32 bits）
  - `memLen` と `memHash`（**trap 後も含む**全 64KiB 以上のメモリの FNV-1a 32bit）
  - 各 mutable global
  - `hostCalls` と `hostArgSum`（imported host の副作用）
- host import は V8 側と生成 MoonBit 側で同一実装（`x & 0xfff0` への i32 書き込み、
  `(x ^ 0x5a5a5a5a) + calls` を返す）。call を跨ぐ転送・削除がメモリ差分で
  検出できる。

### 5.2 生成器と固定 seed

- `generateCase(masterSeed, caseId)` は `mixSeed` から作った per-case RNG だけで
  決定的。batch は `batchIndex` と `batchSize` で case 範囲を切る。
- 1 batch = 128 関数を 1 モジュールにまとめ、transpile と `moon build --target js`
  を償却する。各関数は独立で、fresh Module ごとに実行する。
- 入力は boundary-biased（0, 1, 2, 4, 0xfff0, 0xfffc, 0xffff, 0x10000,
  0x7ffffff0, 0x80000000, 0xfffffffc, 0xffffffff 等）と乱数を混ぜる。
  1 case あたり 3 入力（既定）で、10,000 cases = 30,000 実行。
- 危険形を意図的に混入: wrap alias pair（#98 alias-mem の反例形）、
  frame trap pattern、shadow-stack pattern、partial overlap。
- 失敗時は master seed・caseId・per-case seed・入力・差分を
  `failures/case-<id>-<backend>/` に保存し、`shrink.mjs` が文単位で縮小する。
  縮小候補は毎回 wat2wasm で再検証し、candidate で再 transpile・再実行して
  差分が残るものだけ採用する。

### 5.3 実測結果

固定 seed `20261223`、`--cases 10000 --batch-size 128 --inputs 3 --jobs 8` の実測
（`.local/phase20-d/harness-10000/report.json`）:

| 項目 | 結果 |
|---|---:|
| 生成 case（関数）数 | 10,000（79 batches） |
| 実行回数 | oracle 30,000 / BASE 30,000 / candidate 30,000 |
| **BASE 失敗** | **0 / 30,000 実行** |
| **candidate 失敗** | **0 / 30,000 実行** |
| compile error / harness error | 0 / 0 |
| 実行時間 | 774.4 s（8 worker、Apple M4 arm64） |
| 比較チャネル | trap（有無+kind）、return、memLen、memHash（trap 後含む）、globals ×2、hostCalls、hostArgSum |

BASE の既存最適化は生成コードで実際に発火している（`ssa_simplify` 合算、BASE と
candidate で同一）:

| 規則 | 適用回数 | 規則 | 適用回数 |
|---|---:|---|---:|
| r02 | 53,175 | constprop | 97,782 |
| r03 | 2,371 | cse | 280,563 |
| r04 | 2,418 | dce | 132,612 |
| r05 | 15 | range | 307,182 |
| **load-fwd** | **12,484** | **store-elim** | **131** |
| licm | 3,376 | addr | 266,172 |
| **bce** | **43,478** | expr | 416,790 |

この分布で BASE の `load-fwd`・`store-elim`・`bce` が 0 不一致だったことは、
少なくとも生成した危険形（wrap alias pair、frame trap、shadow-stack、部分重複、
call/grow barrier、OOB trap 等）に対して BASE の既存解析が保守的であることを示す。
一方でこれは生成分布に対する実測であり、BASE 全体の正当性証明ではない。

#### ハーネス自身の妥当性（BASE と既知の危険候補）

- **BASE 既定**: 10,000 cases / 30,000 実行で失敗 0（上記）。BASE の既存
  `load-fwd` / `store-elim` / `addr` / `bce` 等は生成した危険形を誤変換しない。
- **感度確認（PR #98 `alias-mem`）**: `f5d1850...` を `.local/phase20-d/pr98-src`
  に展開してビルドし、candidate を `--ssa-simplify=all,alias-mem` として実行。
  256 cases（batch 64 × 4、768 実行）で **candidate 3 失敗 / 768 実行**、
  BASE 0 失敗。差分は `memory` / `global1` / `trap` 等。縮小器が実際に
  差分を再現する小モジュールへ削減した（例: 797 bytes、3 文、`trap` 差分）。
  → ハーネスは trap 消去・trap 時メモリ改変を検出できる。
- 同じ PR #98 の `stack-sroa` は、本書の生成形（`local.tee` を SP 更新内に置く
  形）では CLI 上適用 0 で、検出テストにはならなかった。独立 SROA 候補の
  P0（`mem[0]=2→1`）は Phase 19 の記録と本書の回帰テストで固定し、
  将来同種の候補を harness に渡せば同じ観測チャネルで検出できる設計。
- `node --test tools/phase20_sroa/harness.test.mjs`: **13/13 PASS**
  （生成の決定性・wat2wasm 妥当性・FNV ベクトル・trap 語彙正規化・
  全観測チャネルの差分検出・trap 後メモリのオラクル・runner export・
  縮小候補の単調性）。

## 6. 回帰テストで固定した反例

`internal/ssa_pass/phase20_sroa_regression_wbtest.mbt`（6 件、`moon test` で PASS）:

1. **#98 alias-mem wrap（load→load）**: `load p[0]` → `load (p-1)[offset=1]` →
   add。`PassConfig::all()` + memory で IR 不変、`load-fwd=0`、positions 不変。
   `phase10_mem_disjoint` / `phase10_addr_span_no_wrap` が false であることも固定。
2. **#98 alias-mem wrap（store→load）**: `store p[0]=42` → `load (p-1)[offset=1]`。
   IR 不変、`load-fwd=0`、`store-elim=0`。
3. **stack-sroa の区間内 trap store 削除（未知 base）**: `store p[0]=1` →
   `store p[0]=2` → `load p[offset=65536]` → `store p[0]=3`。全 store と load が
   残り、positions 不変（中間 store を trap 前に消さない）。
4. **独立 SROA の `mem[0]=2→1`（masked frame slot）**: `base = p & 0xfff0`、
   `store base[0]=1` → `store base[0]=2` → `load base[offset=65536]`（常に OOB）→
   `store base[0]=3`。BCE で非 trap な store 1 だけが `store-elim` で削除され、
   **store 2（value=2）と OOB load と store 3 は残る**。trap 時点のメモリは 2。
5. **部分幅 store 非転送**: `store8 p[0]=0x11` → `load i32 p[0]`。IR 不変。
6. **call / memory.grow barrier**: `store p[0]=7` → `call host(p)` →
   `load p[0]`、および `store p[0]=7` → `memory.grow 1` → `load p[0]`。
   IR 不変、転送・削除なし。

既存 `phase19_alias_counterexample_wbtest.mbt` も維持されている
（`moon test --target native internal/ssa_pass` 227/227 PASS）。

## 7. 形式補題と `moon prove` の扱い

個別のアドレス・区間補題（数学的表現）:

- **L1 (effective-address exactness)**: `base ∈ [umin, umax]`、`acc` を符号付き
  i32 定数和、`off` を u32 offset、`width > 0` とし、
  `umin + acc >= 0` かつ `umax + acc + off + width <= 0x7FFFFFF0` なら、
  `((base + acc) mod 2^32) +u32 off = base + acc + off` かつ加算は wrap せず
  32bit に収まる。→ `d1_addr_of` の normalized match 条件。
- **L2 (wrap counterexample)**: `p = 0`, `acc = -1`, `off = 1` のとき
  `((0 - 1) mod 2^32) +u32 1 = 0x100000000 > 0x7FFFFFF0` で trap し、
  `p + 0 = 0` の成功アクセスと等しくない。→ `wrap-unproven` テスト。
- **L3 (interval disjointness)**: 同一基底・no-wrap 証明済みで
  `[a, a+wa)` と `[b, b+wb)` が `a+wa <= b` または `b+wb <= a` なら交差しない。
  → `phase10_byte_intervals_disjoint` / `phase10_mem_disjoint` テスト。
- **L4 (trap preservation for D1)**: store が成功して到達し、load が同じ
  実効アドレス・同じ幅なら、メモリ非縮小のため load は trap しない。
- **L5 (trap-time visibility)**: 区間内の trap し得る演算より前に実行された
  store を削除すると、trap 後メモリが変わり得る（反例 3/4）。

**`moon prove` / Z3 の実行状況**: 手元環境に `z3` 実行ファイルが無く
（`which z3` 不検出）、`moon prove` による機械検証は**未実行**である。
上記は本書とテストで明示した個別補題であり、証明済み補題・D1 解析の健全性・
コンパイラ全体（lowering/runtime/その他最適化）の正当性を混同しない。
特に L4 は D1 の「store 保持 + 同一実効アドレス」の条件付き主張であり、
D2–D4 や BASE 全体の正当性を証明するものではない。

## 8. コマンドと結果

| コマンド | 結果 |
|---|---|
| `node --test tools/phase20_sroa/harness.test.mjs` | **PASS 13 / 13** |
| `node tools/phase20_sroa/harness.mjs --cases 10000 --seed 20261223 --batch-size 128 --inputs 3 --jobs 8` | **PASS 10,000 cases / 30,000 実行、BASE 0 失敗、candidate 0 失敗、compile error 0** |
| 同上、PR #98 `alias-mem` を candidate に指定（`--cases 256 --batch-size 64 --jobs 4 --candidate-args "--ssa-simplify=all,alias-mem" --shrink 1 --max-shrink-failures 1`） | **検出 PASS: candidate 3 失敗 / 768 実行、BASE 0 失敗**。縮小器が 1 件を再現可能な小 WAT へ削減（trial 40 で 16 削減、`memory,global1` 差分等） |
| `moon check --deny-warn` | **PASS**（`Finished, 0 errors`） |
| `moon test --target native internal/ssa_pass` | **PASS 227 / 227**（既存 212 + Phase 20 回帰 6 + D1 解析 9 = 新規 15 件を含む） |
| `moon info` / `moon fmt` | 実行済み。`.mbti` 差分は `analyze_sroa_d1` / `SroaD1Analysis` / `SroaD1Forward` の追加のみ |
| `moon prove` / Z3 | **未実行**（`z3` が手元に無い） |
| `moon test --target all --release` | 未実行（対象パッケージの native テストのみ実行） |
| 実アプリ（DuckDB / unkernel） | 未実行（変換未配線） |


## 9. 残リスク・未実施

- **変換は未配線**。D1 解析の候補を IR に適用する経路はない。将来配線する場合は
  Parent 管理の `PassConfig` / CLI / lowering と、D1 以外（D2–D4）の独立証明が
  必要。
- **D1 解析の検証範囲**: whitebox テストで主要条件を固定したが、全 OpKind・
  全制御構造・全 terminator・SIMD/例外/atomic の網羅的検証はしていない。
  未知の OpKind は `d1_use_allowed` で escape 側に倒れる設計だが、形式的証明は
  未実施。
- **harness の網羅性**: 10,000 cases は固定 seed のランダム生成であり、
  shared memory / atomic / SIMD lane / 例外処理 / multi-memory / memory64 は
  生成しない。trap kind は算術 trap を `arithmetic` に正規化しており、
  ゼロ除算と整数オーバーフローの区別は生成 runtime の語彙では検証できない。
  OOB / unreachable は厳密に比較する。
- **BASE の既存最適化**: 10,000 cases で不一致 0 は生成分布に対する結果で、
  BASE 全体の正当性を証明しない。
- **#98 stack-sroa の感度テスト**: 本書の生成形では適用 0 のため、#98
  stack-sroa 固有の反例を harness で再検出するテストにはなっていない。
  独立 SROA 候補の P0 は Phase 19 の記録と回帰テストで固定。
- **`moon prove` / Z3**: 未実行（z3 不在）。CI pin の moon 版でも再実行していない。
- **実アプリ**: DuckDB / unkernel 等での計測は行っていない（変換未配線のため）。
