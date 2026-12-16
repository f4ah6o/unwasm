# wasm2moon Structured SSA 移行アーキテクチャ契約（v0.1）

本書は wasm2moon の全対応演算を「構造化制御を保持した型付き SSA」へ移行するための共通契約である。
実装・最適化・検証・レビューは本書の不変条件とインタフェースに従う。変更は Root の承認と独立レビューを要する。

- 基準 SHA: `3f5622bd1a6480040058c26ae583ce73bea1102c`（origin/main, PR #25 merge）
- 対象リポジトリ: `f4ah6o/wasm2moon`（private 共有 checkout とは別の専用 worktree で作業する）
- 目的優先順位: (1) Wasm 意味論・評価順序・トラップ・観測可能副作用・既存命令対応・公開 API・生成パッケージ呼び出し規約の維持
  (2) 全対応演算の型付き SSA 化 (3) 最適化と描画の分離（型付き MoonBit AST + Pretty Printer、文字列による演算隠蔽の全廃）
  (4) 実測に基づく性能改善 (5) 正しさ・移行率・証明範囲・性能を別々に判定する。

## 0. 用語

| 用語 | 定義 |
|---|---|
| Legacy | 旧 `emitter_func.mbt` のスタックマシン方式（`EvalStmt`/`PureExpr`/`Inline(String)` を含む文字列合成）。Phase 14 で撤去済み（現行コードには存在しない）。 |
| SSI | Structured SSA IR（`internal/ssa`）。関数ごとに型付き値・演算・領域を持つ唯一の新 IR。 |
| Moon AST | 出力用の型付き MoonBit AST（`internal/moon_ast`）。最適化結果をここへ lower し、Pretty Printer だけが文字列化する。 |
| 領域 (Region) | `block`/`loop`/`if` の枝・関数本体を表す構造化制御単位。引数・演算列・終端・結果型を持つ。 |
| 値 (Value) | 関数内で一意な型付き ID。定義元は関数引数・領域引数・演算結果のいずれか一つだけ（SSA 不変条件）。 |
| 効果 (Effect) | 演算の trap 可能性、メモリ・グローバル・テーブル読み書き、呼び出し、ホスト再入、同期、制御。 |

「独立した 3 種類の IR を作らない」— SSI と Moon AST は直列変換の 2 段であり、どちらも演算を文字列で保持しない。
Legacy の VSA（EvalStmt）は Phase 14 で撤去済みの旧合成器であり、新 IR の代替ではない。

## 1. 不変条件（違反したらマージしない）

1. **意味論保存**: 評価順序、trap の種類と順序、ホスト副作用、メモリ・グローバル・テーブルの観測結果、呼び出し回数を Legacy と一致させる。NaN payload・±0・非正規数はビット表現を維持する（fast-math 禁止）。
2. **単一評価**: 各 SSI 値は 1 回だけ評価される。`select` の両辺、`if` の選択枝だけの評価、`drop` が効果を消さないことは構造で保証する（文字列遅延評価に依存しない）。
3. **SSA**: 各値の定義は一意で、使用は定義に支配される。可変 local は「現在値への対応」で扱い、合流・ループ運搬値は領域引数と結果で表す。並列コピーは全ソースを保存してから書く。
4. **効果順序**: phase 1〜13 では、純粋かつ非 trap と確認できる演算以外は元の命令順の単一順序に固定する。未知の効果は保守的に扱う。
5. **文字列禁止**: 演算コードを文字列で生成・分岐・束縛する経路（`Inline(String)`・式文字列連結・`Predicate(String)` 相当の新設）を新 IR・新 AST に作らない。文字列化は最終 Pretty Printer と、モジュール外枠・識別子・診断・ランタイム本体テンプレートに限る。
6. **正直な失敗**: 内部エラー・Verifier 失敗・途中出力を隠さない。`strict` モードではフォールバックしない。混在モードのフォールバックは「明示的に未対応の命令」だけを理由に許可し、関数数・理由を統計へ記録する。
7. **公開 API 維持**: `decode`/`transpile` の既存シグネチャ、生成パッケージの関数シグネチャ・呼び出し規約（`pub fn name(rt : @rt.Runtime, p_N : T, ...) -> R`）・ファイル構成を維持する。追加は加算のみ。
8. **テスト改変禁止**: テスト削除・暗黙 skip・ratchet 緩和・根拠なき期待値変更を行わない。

## 2. パイプライン

```
Wasm bytes
  → decode（既存 decoder.mbt / ast.mbt: 維持）
  → Wasm AST
  → [新] Wasm→SSI 変換（関数ごと、Root パッケージ ssa_build.mbt）
  → [新] SSI Verifier（構築直後・各パス後・テスト時）
  → [新] 独立最適化パス（R01〜R05, 範囲解析, CSE, DCE, 分岐, メモリ, ループ。ON/OFF 可）
  → [新] 再検証
  → [新] SSI→Moon AST lower（internal/moon_backend）
  → [新] Pretty Printer（internal/moon_ast）
  → 既存 module plan / chunk / boot / rt / データの外枠生成（emitter_pkg.mbt: 維持）
```

関数単位で Legacy と SSI を切り替える。関数のローカル・スロット宣言を出力する前に経路を決定する。

## 3. パッケージ構成と依存

| パッケージ | 責務 | 依存 |
|---|---|---|
| `f4ah6o/wasm2moon`（Root） | decode/transpile、module plan、chunk、boot、rt 外枠、モード選択、Wasm→SSI 変換、統計、公開 API | internal/ssa, internal/moon_ast, internal/moon_backend |
| `internal/ssa` | IR 型、Builder、Verifier、決定的 dump、エフェクト表、最適化パス | なし（Root の型を import しない） |
| `internal/moon_ast` | 型付き MoonBit AST、Pretty Printer、構文検証 | なし |
| `internal/moon_backend` | SSI→Moon AST lower、命名、並列コピー、領域結果 slot | internal/ssa, internal/moon_ast |

- 循環依存禁止。Root は SSI の `Instr` 相当を持たず、Root 側の変換関数が Legacy `Instr` を SSI Builder 呼び出しへ写す。
- `internal/*` の pub API は Root パッケージのみが利用し、`.mbti`（公開 API 面）には現れない。

## 4. SSI データモデル（`internal/ssa`）

```moonbit
pub(all) enum SType { I32; I64; F32; F64; V128; FuncRef; ExternRef }

pub(all) struct ValueId { index : Int }        // 関数内で一意
pub(all) struct LabelId { index : Int }        // 領域ラベル（関数内で一意）

pub(all) struct Func {
  params : Array[SType]
  results : Array[SType]
  locals : Array[SType]          // パラメータ以外の宣言ローカル（型のみ）
  mutable_locals : Array[Int]    // 書き込みのある local 添字（昇順・パラメータ含む）
  values : Array[SType]          // ValueId.index -> 型
  body : Region
}
```

### 4.1 領域

```moonbit
pub(all) struct Region {
  label : LabelId?              // 分岐ターゲット（関数本体は None。関数ラベルは BranchTarget::Function で表す）
  params : Array[SType]         // = Wasm ブロック引数 ++ 状態引数（関数本体は []）
  results : Array[SType]        // = Wasm ブロック結果 ++ 状態結果（関数本体は Func.results のみ）
  value_param_count : Int       // Wasm ブロック引数の個数（残りは状態。関数本体は 0）
  value_result_count : Int      // Wasm ブロック結果の個数（残りは状態。関数本体は results.length()）
  param_values : Array[ValueId] // 領域引数の定義点（params と同順・同数。関数本体は []）
  ops : Array[Op]               // 元の命令順
  term : Terminator
}
```

- 領域は必ず 1 つの終端で終わる。**関数本体領域（`Func.body`）は例外**:
  `params=[]`、`results=Func.results`（**状態を含めない**）、`value_param_count=0`、
  `value_result_count=Func.results.length()`、`param_values=[]`。
  状態写像は関数入口で関数引数/ゼロ値から初期化し、通常出口（fallthrough）は
  `Yield(Func.results)`、明示 `return` は `Return(Func.results)` で状態を破棄する。
- 関数本体以外の領域は `params`/`results` = Wasm ブロック引数/結果 ++ 状態引数/結果。
  状態引数・状態結果の型は `mutable_locals` の順（昇順）に一致し、`value_*_count` 以降に位置する。
- `param_values` は領域入口で定義される値 ID（関数本体は空）。Verifier は型一致・一意性・
  領域内可視性をこの配列から検査する（暗黙の ID 採番順に依存しない）。
- Phase 1 では全 `mutable_locals` を各領域で運搬する（初版の安全側）。運搬を生きている local だけに絞る最適化は後段の独立パスとして行い、Verifier は縮約後も同じ規則で検査できるよう `state_map`（元 local 添字 → 状態位置）を導入する余地を残す。

### 4.2 終端

```moonbit
pub(all) enum BranchTarget {
  Label(LabelId)   // 現在の領域自身、または外側の領域
  Function         // 関数ラベル（条件付き return を含む）
}

pub(all) enum Terminator {
  Yield(Array[ValueId])                            // 通常出口。型 = Region.results
  Br(LabelId, Array[ValueId])                      // 無条件分岐（現在/外側の領域）
  BrTable(ValueId, Array[BranchTarget], Array[ValueId]) // index 値、飛び先（先頭が default）
  Return(Array[ValueId])                           // 関数終了。任意の領域の終端として許可。型 = Func.results
  Unreachable
}
```

- **ラベル可視性**: 分岐ターゲットは「現在の領域自身」または「外側の領域」のみ。子孫のラベルは不可。
  現在の Block/If への分岐はその領域の結果で脱出し、現在の Loop への分岐は次反復（continue）になる。
- **関数ラベル**: `br N`（N = 現在の領域数）は関数終了。無条件なら `Terminator::Return`、
  `br_if`/`br_table` のように条件付き・表形式なら `BranchTarget::Function` を用いる。
- **分岐引数の型**: 「ターゲットの Wasm 型列 ++ 現在の状態値列」。Wasm 型列は
  Loop なら `params[0..value_param_count]`、Block/If なら `results[0..value_result_count]`、
  `BranchTarget::Function` なら `Func.results`。状態部分は全ターゲットに同じ現在値列を渡し、
  Function では関数終了時に破棄する（§6.1 item 8-10, 16 と同じ規則）。
- `br_table` の型一致は **Wasm 型列（状態部分を除く）** で判定する。状態部分は同一値列なので
  stateful 関数で block ラベルと function ラベルを混在させてよい（Wasm 仕様のラベル型一致と同じ）。
- `Return` は任意の領域に置ける。引数型 = `Func.results`（状態は運ばない）。
  Return した領域は親へ結果を渡さない（親の後続は unreachable）。
- 領域最後の `Br`/`Return`/`Unreachable` は到達不能コードの残りを表さない（到達不能命令は Builder が構築時に破棄する）。

### 4.3 演算

`Op` は `kind`（演算種別・即値・入力・出力）と `pos`（元命令列の通し位置。Builder が深さ優先で付与）を持つ。

```moonbit
pub(all) struct Op { pos : Int; kind : OpKind }

pub(all) enum OpKind {
  // Phase 1 で構築する演算
  Const(ConstLit, ValueId)                        // 出力 1
  Bin(BinOp, ValueId, ValueId, ValueId)           // Phase 1-4: i32/i64 30 種。Phase 6: f32/f64 14 種
  // Phase 1 は型のみ（構造検査用）。Builder の構築 API と lower は Phase 2/3
  // 以降の Phase で追加（variant を増やす。文字列・catch-all の抜け道は不可）
  Un(UnOp, ValueId, ValueId)                      // Phase 4: 16 種。Phase 6: float 単項 14 + 変換 22 = 36 種
  Cmp(CmpOp, ValueId, ValueId, ValueId)           // Phase 4: 20 種。Phase 6: f32/f64 12 種（結果は常に I32）
  Select(ValueId, ValueId, ValueId, ValueId)      // Phase 2a: cond, a, b -> out（両辺は評価済み = ANF）
  Drop(ValueId)                                   // Phase 2a: 効果は消さない（lower は no-op。値の定義は残す）
  LocalGet(Int32, ValueId)                        // Phase 2a: 可変 local の現在値取得（不変 param は直接利用）
  LocalSet(Int32, ValueId)                        // Phase 2a: 状態更新のみ（効果順序には参加。writes_local）
  LocalTee(Int32, ValueId, ValueId)               // Phase 2a: 状態更新 + 値をスタックに残す
  GlobalGet(Int, ValueId) / GlobalSet(Int, ValueId)
  Load(LoadKind, MemArg, ValueId, ValueId) / Store(StoreKind, MemArg, ValueId, ValueId)
  MemSize(Int, ValueId) / MemGrow(Int, ValueId, ValueId)
  Call(Int, Array[ValueId], Array[ValueId]) / CallIndirect(...)
  RefNull(SType, ValueId) / RefFunc(Int, ValueId) / RefIsNull(ValueId, ValueId)
  Block(Array[ValueId], Region, Array[ValueId])   // 入口引数, 領域, 出力（= 領域 results）
  Loop(Array[ValueId], Region, Array[ValueId])
  If(ValueId, Array[ValueId], Region, Region, Array[ValueId]) // cond, 入口引数, then, else, 出力
  BrIf(ValueId, BranchTarget, Array[ValueId])     // 非分岐時は継続。引数型は Br と同じ
  // ... Phase 4, 6, 7, 8 で算術・浮動小数点・メモリ・テーブル・atomic 等を追加
}
```

- Phase 6 の enum（`pub(all)`）: `BinOp` 45 種（i32 15 + i64 15 + f32 7 + f64 7 + v128 1）、
  `UnOp` 52 種（i32/i64 16 + float 単項 14 + 変換 22）、`CmpOp` 32 種（i32/i64 20 + f32/f64 12）、
  float 定数は `ConstLit::F32Bits(Int32)` / `F64Bits(Int64)` のビット保持。
  `BinOp::may_trap` は div/rem 8 種のみ true、`UnOp::may_trap` は trunc 8 種のみ true。
  `UnOp` の変換 22: convert 8・trunc 8・demote/promote 2・reinterpret 4。f32/f64 は型付きで混在不可。
  型遷移は Builder/Verifier 共有の表で決める（bin: 同型→同型 15 種ずつ、un: `un_types`、cmp: オペランド同型→I32）。
- 出力は常に新しい `ValueId`。定義元は関数引数・領域引数・演算結果のいずれか 1 つ。
- `Block`/`Loop`/`If` の出力数 = 領域 results 数。状態出力は Builder の状態写像更新に使う（後続の `LocalGet` は状態値ではなく SSA 値で表される）。
- `ConstLit` は `I32(Int)`/`I64(Int64)`/`F32Bits(Int)`/`F64Bits(Int64)`。**浮動小数点定数はビットで保持**し、十進文字列化しない。
- `MemArg` 等の即値は IR 内の型付き構造で持ち、文字列にしない。

### 4.4 可変 local の状態スレッディング

- `mutable_locals` は Root が `collect_modified_locals` 相当で機械的に決定する（Legacy と同条件）。
- Builder は状態写像 `local idx -> ValueId` を保持する。不変 local の `local.get` は関数引数値を返す（演算を生成しない）。可変 local の `local.get` は現在の状態値を返す。
- 関数入口の状態初期値: パラメータは関数引数値、非パラメータは型別ゼロ値による `Const`:
  `I32 → 0`、`I64 → 0L`、`F32 → F32Bits(0)`、`F64 → F64Bits(0)`、参照型 → null（Legacy の `-1` sentinel と同値）。
  非パラメータ**不変** local の `local.get` は、Legacy と同じゼロ値（参照型は null）を返す
  （Phase 1 の適格性では非パラメータ local.get は対象外）。
- `Func` は `local_inits : Array[(Int32, ValueId)]`（local 添字 → 合成ゼロ初期化値。昇順・一意）を持つ。
  `local_inits` は全 mutable 非パラメータ local を網羅し、ほかに「アクセスされた不変非パラメータ local」を
  含めてよい（dump/生成コードで同じゼロ値を共有するため）。
- 関数入口で合成するゼロ初期化 `Const` は「元の命令位置を持たない合成演算」であり、
  その `pos` は関数の先頭命令より小さい連番（負値）とする。dump では
  `  init l<idx> -> v<out> : <ty>`（合成 zero-init 専用行。`pos` は表示しない）として表現し、
  最適化パスの効果順序検査（`pos >= 0` の実命令由来の op のみ対象）には含めない。
- 可変パラメータの初期化は関数引数値 (`p_<idx>`) をそのまま使い、**`local_inits` には含めない**
  （`local_inits` の値は必ず fresh な合成 `Const`。関数引数を参照してはならない）。
  可変パラメータの `local.get` は `LocalGet` 演算を発行する。
- 不変の非パラメータ local の `local.get` は `local_inits` のゼロ値 `Const` を直接スタックに積み、
  `LocalGet` 演算は発行しない（生成コードは `let v = 0` 等）。
- 不変パラメータの `local.get` は関数引数値をそのまま積む（演算なし）。
- `LocalTee` は状態を `value` に更新し、スタックには**新しい ValueId**（out）を積む（out の型 = value の型）。
- `LocalSet`/`LocalTee` は `Effect.writes_local = true` を持ち、movable ではない（順序固定）。
- body 領域は状態 params/results を持たない（P1-03）。状態写像は Verifier のデータフロー事実として
  `local_inits` から初期化し、`LocalSet`/`LocalTee` で更新、`LocalGet` の out は現在の写像値と
  **同一 ValueId** であることを要求する（別名契約。コピー値を作りたくなったら契約を緩和する）。
  構造 op（Phase 2b 以降）の入口では写像を領域の状態引数へ渡し、領域出口の状態結果で写像を更新する。
- 領域へ入るときは状態写像を領域の状態引数（新しい `ValueId`）へ束縛する。出口・分岐では現在の状態値を引数として渡す。領域出力の状態部分で写像を更新する。
- ループ運搬 local はループ領域の状態引数/結果として表される。`continue` 相当の `Br(loop)` は次反復の全引数（params + 状態）を渡す。
- 並列コピー: Backend が分岐・出口で結果 slot へ書くとき、全ソースを一時変数へ退避してから slot へ書く（同一値の重複参照・交差があっても安全）。Legacy `ParallelCopy` の意味論を後継する。

### 4.5 エフェクト

```moonbit
pub(all) struct Effect {
  may_trap : Bool
  reads_memory : Bool; writes_memory : Bool
  reads_global : Bool; writes_global : Bool
  reads_table : Bool; writes_table : Bool
  calls : Bool; host_reentry : Bool; sync : Bool; control : Bool
  writes_local : Bool  // LocalSet/LocalTee（状態写像の順序固定）
  nan : Bool   // 浮動小数点の NaN/±0 自由度に関わる演算（定数折り畳みの制約。順序制約ではない）
}
fn op_effect(kind : OpKind) -> Effect
```

- 「移動可能（movable）」の定義: `may_trap == false` かつ読み書き・呼び出し・再入・同期・制御の
  全フラグが false。それ以外は元命令順の単一順序に固定する（`nan` はビット保持・定数折り畳みの
  制約であり、順序制約には含めない）。
- Phase 7-memory-1: すべての `Load`/`Store` は `may_trap = true`、load は `reads_memory`、store は `writes_memory`、
  `nan = false`。movable でないため既存の pos 単調順序に参加し、DCE/書換えの対象外（Phase 9/10 で拡張するまで）。
- `div_s/div_u/rem_s/rem_u` は `may_trap = true`（rem はゼロ除算のみ trap、`rem_s(MIN, -1) = 0` は trap しない）。
- この定義は `inventory.md` の effects 語彙（`pure/trap/mem-r/.../nan`）と対応する。
- 「範囲解析で trap しないと確認できた」場合の trap 削除は、前提（ValFact 健全性）と反例テスト・差分・独立レビューを伴う独立パスとしてのみ行う（Phase 9/10）。
- 未知の効果は全フラグ保守的 true。

## 5. 構築規則（Wasm AST → SSI）

Root パッケージの `ssa_build.mbt` が `Instr` を走査して Builder を駆動する。

1. **演算列**: 各 Wasm 命令は、対応する `OpKind` を現在領域へ 1 つ追加する。入力は Builder のオペランドスタックから取り出した既存 `ValueId`。出力は新しい `ValueId`。
2. **local.get/set/tee**: §4.4 の状態写像で処理する。`local.tee` は「set して同じ値を push」。
3. **block/loop/if**: 領域を開始し、Wasm のブロック引数をスタックから消費して領域引数へ束縛する。本体構築後に終端を確定して領域を閉じ、`Block`/`Loop`/`If` 演算として親領域へ追加する。`if` の else 省略時は、引数をそのまま返す（状態は引き継ぐ）空領域を合成する。
4. **分岐**: `br l` は現在の領域スタックの深さ `l` を解決する。`l < 領域数` ならその領域自身/外側の
   `Terminator::Br`、`l == 領域数` なら関数ラベル = `Terminator::Return`（型 = `Func.results`）。
   `l > 領域数` は不正（Builder エラー）。分岐を記録したらその領域の残り命令は破棄する。
   `br_if` は `OpKind::BrIf` として記録し、非分岐時のスタック状態を保持する（SSA なので分岐引数は
   値の再利用であり破壊しない）。ターゲットが関数ラベルなら `BranchTarget::Function`。
   `br_table` は `Terminator::BrTable`（ターゲットは `BranchTarget` の列）。全ターゲットの型列一致を
   Verifier が検査する。自己ラベル（Block/If = 脱出、Loop = continue）を含めて良い。
5. **return / unreachable**: `return` は任意の領域で `Terminator::Return`。
   `unreachable` は `Terminator::Unreachable`。到達不能が確定した時点でその領域の残り命令は
   構築しない（実行不能コードの破棄。Wasm 検証上のスタック多相は実行意味論に影響しない）。
   **到達不能の親への伝播（終端・ターゲット別）**。領域の `term` が次のとき、親の後続への到達性は:

   | term | 親の後続 | 理由 |
   |---|---|---|
   | `Yield` | 到達可能 | 正常 fallthrough |
   | `Br(self)`（Block/If） | 到達可能 | 自身のラベルへの脱出は正常出口 |
   | `Br(self)`（Loop） | 到達不能（この経路では） | continue であり脱出ではない。他の出口で決まる |
   | `Br(outer)` / `Return` / `Unreachable` | 到達不能 | 親の外へ移る |
   | `BrTable(targets)` | **いずれかのターゲットが self(Block/If) なら到達可能**。self(Loop) のみ・outer のみ・Function のみなら到達不能 | 脱出経路の有無で決まる |
   | `If` の枝 | 両枝とも到達不能なら親も到達不能、片方でも到達可能なら到達可能 | 選択枝 |
   | Block/Loop op の後続 | Block: その領域への正常出口（Yield/self Br）が存在すれば到達可能。**Loop: 正常終了（`Yield`）の経路が存在する場合のみ**到達可能（outer Br / Return は後続を実行しない） | 構造的出口 |

   **入れ子からの脱出**: 子孫領域から祖先の Block/If 自身のラベルへ分岐した場合、それは祖先の正常出口経路
   である（例: `if (c) { block { br 1 } }` の if 後の後続は到達可能）。祖先より外（祖先の親）への脱出は
   祖先の後続を到達不能にする。
   Builder と `ssa_eligibility_reason` は同一の伝播規則を使う（Phase 3 で実装済み）。Phase 1 の平坦関数は
   「無条件終端後の同一命令列を捨てる」だけで足りる。
6. **select**: 3 オペランド（真値・偽値は評価済みの値）を消費し `OpKind::Select`。両辺を遅延評価しない構造にする。
7. **drop**: `OpKind::Drop`。値生成演算が効果・trap を持つ場合は演算列に残るため、drop が効果を消さない。
8. **浮動小数点定数**: `F32Bits`/`F64Bits` を保持。`F32Nearest` 等の丸めは演算として表現し、定数折り畳み時も Wasm 仕様の NaN 自由度を尊重する。
9. **関数適格性**: Root の `ssa_eligibility_reason(ft, body) -> String?` が関数単位で判定し、
   不適格なら理由キー（最初の 1 個）を返す。Phase 1 ではシグネチャ型・結果個数 ≤ 1・
   可変 local なし・命令ホワイトリストを検査していたが、Phase 3/6/7 で構造制御・f32/f64・
   v128・参照型・多値結果・imported linking を順次適格化した。現在は関数本体の命令走査が
   未対応命令・範囲外索引・table 型不一致などを `<mnemonic>@<idx>` / `multi-memory` /
   `memory64` / `memory-absent` / `call_indirect@<idx>` / `table-type:<name>` 等の理由キーで
   返す（詳細は §12.20〜§12.27）。
   混在モードは関数全体を Legacy へ回して理由と件数を統計に記録する。
   **Builder の途中失敗・Verifier 失敗・lower 失敗による Legacy フォールバックは禁止**（エラーとして表面化）。
   strict モードでは不適格関数自体が `TranspileError`。

## 6. Verifier（`internal/ssa`）

構築直後、最適化パスのテスト時、および `ssa_debug_verify` 有効時に実行する。違反は `(code, message, 位置)` で報告する。

### 6.1 構造検査

検査は「定義点の可視性（スコープ）」と「終端別の型検査」の 2 層で行う。

**A. 値・スコープ**
1. `ValueId` は `Func.values` の範囲内。値の定義点は関数引数・`Region.param_values`・
   演算出力のいずれか 1 つだけ（一意）。
2. `Func.values[id]` の型は、定義点（関数引数型・領域 params 型・演算出力型）と一致する。
3. 使用は定義に支配される: 使用してよい値は「**関数引数（Func.params の値 ID。関数全体で可視）**」
   「同じ領域で先行して定義された値」「可視な外側領域で先行して定義された値」「現在および外側領域の
   `param_values`」のみ。子領域で定義した値は親・兄弟領域では使えない。
4. `param_values` の長さは `params` と同数・同順。型一致・一意定義。

**B. 領域シグネチャと終端（終端別に検査する）**
5. `Block`/`Loop`/`If` の入口引数（`entry`）の個数・型 = 対象領域の `params`。
   `If` の両枝の `params`/`results` は一致する（関数本体領域は対象外）。
6. 演算出力の個数・型: `Block`/`Loop`/`If` の `out` = 領域 `results`。
7. `Yield` の引数型 = その領域の `results`（関数本体では `Func.results`）。
8. `Br(Label, args)`: ターゲットは現在の領域自身か外側の領域（子孫は不可）。
   **分岐引数は「ターゲットの Wasm 型列 ++ 現在の状態値列」**で、状態は全分岐ターゲットに
   対して同一の現在値列を渡す（関数本体を除く領域のみ。関数本体に状態は無い）。
   Wasm 型列は、ターゲットが Loop なら `params[0..value_param_count]`、Block/If なら
   `results[0..value_result_count]`。
9. `BrIf(cond, target, args)`: `cond` は i32。型規則は 8 と同じ。
   `BranchTarget::Function` の場合、Wasm 型列 = `Func.results`、args = `Func.results ++ 現在の状態値列`
   （状態部分は関数終了時に破棄される）。
10. `BrTable(index, targets, args)`: `index` は i32。全 `targets` の **Wasm 型列（状態部分を除く）** は
    互いに一致し、`args` 先頭部分の型と一致する。状態部分は同一の現在値列なので自動的に一致する
    （stateful な関数で block ラベルと function ラベルを混在させてよい）。`BranchTarget::Function` を含めてよい。
11. `Return(args)`: 任意の領域で許可。引数型 = `Func.results`。
    **Return した領域は `results` を親へ渡さない**（当該領域の通常出口は到達不能）。
12. `Unreachable`: 引数なし。領域の通常出口は到達不能。
13. `local_inits` は昇順・一意。全 mutable 非パラメータ local を網羅し、値の型 = local 型。
    `pos < 0` の合成 init `Const` と 1:1 対応する。状態写像は `local_inits`/関数引数で初期化し、
    ops を順に走査して更新する: `LocalSet`/`LocalTee` で更新、`LocalGet` の out は現在の写像値と同一 ValueId。
    local 添字は関数の local 数内。不変 local への `LocalSet`/`LocalTee`、`local_inits` に無い
    可変 local の `LocalGet` はエラー。
15. `Select` の cond は i32、a/b は同型、out はその型。`Drop` の入力は任意の型。
    `Bin` は両オペランドと結果が同型（i32 または i64）。`Un` は `un_types` の遷移どおりで、
    出力は遷移表の型。`Cmp` は両オペランドが同型（i32 または i64）で結果は常に I32。
    `Bin(div/rem)` は `may_trap = true` で効果順序の対象。
16. 領域は必ず 1 つの終端を持ち、`Func.body` の `params=[]`・`results=Func.results`・
    `value_param_count=0`・`value_result_count=Func.results.length()`・`param_values=[]`
    （§4.1 の関数本体例外）。
17. `mutable_locals` は昇順・一意。関数本体以外の領域で
    `params.length() == value_param_count + mutable_locals.length()`、
    `results.length() == value_result_count + mutable_locals.length()`、
    状態部分の型列が `mutable_locals` の型と一致する。関数本体には状態 arity 検査を適用しない。
18. `If`/`BrIf`/`BrTable` の `cond`/`index` は i32。`LabelId` は関数内で一意（同一 `If` の then/else の
    2 領域だけは同じ LabelId を共有してよい。Wasm の if は 1 ラベルであるため）。定義する領域は 1 つ
    （共有 If の場合は 2 つ）。非 body 領域はラベル必須（`E_SSA_BAD_LABEL`）。
19. `If` の両枝は `params`/`results`/`value_param_count`/`value_result_count` が一致する。
    `Yield`/`Br`/`BrIf`/`BrTable`/構造 op の状態部分は **現在の状態写像値と同一 ValueId（identity）**であること
    （領域入口 `entry` の状態部分は型一致のみ）。領域入口では `param_values` が params と同順・同数。
20. 状態結果の arity・型は `Yield`/`Br`/`BrIf`/`BrTable` の全出口で一致する（`BranchTarget::Function` も状態部分を運び、関数終了時に破棄する。`Return` は状態を運ばない）。

### 6.2 効果順序検査

1. 各領域の `ops` は `pos` が狭義単調増加（構築順）。
2. 深さ優先の構築順（領域を先頭から再帰的にたどる順）で、「移動可能でない」演算
   （§4.5 の movable 定義。`may_trap`・メモリ/グローバル/テーブル読み書き・呼び出し・
   ホスト再入・同期・**制御**のいずれかを持つもの）の `pos` が狭義単調増加であること。
   これにより BrIf/Block/Loop/If をまたいだ効果演算の移動を検出する。
   純粋かつ非 trap な演算の並べ替えは許可する。
3. `pos` は構築時の元命令位置であり、最適化パスは振り直し禁止（verifier だけでは再採番を
   検出できないため、パス実装の不変条件としてテストで固定する）。

### 6.3 意味論との関係

Verifier は「IR 内部の構造的整合性」を検査するものであり、Wasm 意味論との等価性は証明しない。等価性は差分テスト（§9）と形式検証（独立仕様モデル）で担保する。Verifier 通過を正しさの証明として扱わない。

### 6.4 負例 fixture

`internal/ssa` の wbtest と Root の統合 wbtest に、正常系だけでなく最低限次の負例を置く（各 negative は対応する Verifier エラーコードを返すこと）:
未定義値の使用、型不一致、二重定義、先行定義前の使用、スコープ外参照（子領域の値を親で使用）、
不正・子孫ラベルへの分岐、分岐引数の個数不一致、分岐引数の型不一致、`br_table` ターゲット間の型不一致、
`If` 両枝の結果不一致、`Yield` の arity 不一致、関数結果 arity 不一致、ネスト位置での `Return` arity 不一致、
状態 arity 不一致、`Block`/`Loop`/`If` の出力 arity/型不一致、`value_param_count`/`value_result_count` 不整合、
`If` cond・`BrIf` cond・`BrTable` index の非 i32、`LabelId` の重複、`param_values` の型不一致/欠落、
効果順序逆転（BrIf の前後で効果演算を入れ替えた IR）。
**正常系**として、自己ラベル Br（Block 脱出・Loop continue）、関数ラベルへの `br_if`/`br_table`（条件付き return）、
ネストした `return`、`If`/`block` 内 Return を必ず含める。
`Region.term` は非 Optional のため「終端欠落」は型で表現できず、Builder の `finish()` エラーで検査する。

## 7. MoonBit AST と Pretty Printer（`internal/moon_ast`）

### 7.1 型

```moonbit
pub(all) enum MType {
  Unit
  Bool
  Int; Int64; Float; Double
  Tuple(Array[MType])
  Ref(MType)              // 将来（参照型・table 要素）
}
```

### 7.2 AST

```moonbit
pub(all) enum MLit { Int(Int); I64(Int64); F32Bits(Int); F64Bits(Int64); Str(String); Unit }

pub(all) enum MExpr {
  Lit(MLit)
  Var(String)
  Bin(MBinOp, MExpr, MExpr)
  Un(MUnOp, MExpr)
  Call(MCallTarget, Array[MExpr])       // 自由関数呼び出し（@rt.* / 同一パッケージ関数）
  Method(MExpr, String, Array[MExpr])
  Index(MExpr, MExpr)                   // 配列・メモリアクセス
  Field(MExpr, String)
  If(MExpr, MExpr, MExpr)               // 値返し if
  Tuple(Array[MExpr])
  Cast(MExpr, MType)                    // to_int() 等の明示変換
  Un(MUnOp, MExpr)                      // Phase 4: clz/ctz/popcnt/eqz/wrap/extend
  Cmp(MCmpOp, MExpr, MExpr)             // Phase 4: 比較（Bool。i32 化は @rt.b2i）
  Break(String, MExpr?)                 // ラベル付き break（値返し可）
  Continue(String)
  Abort(MExpr)                          // 診断文字列は呼び出し側で構築
}

pub(all) struct MBind { name : String; ty : MType; expr : MExpr }  // let / let mut 用

pub(all) enum MStmt {
  Let(Array[String], MExpr)             // let (a, b) = e / let a = e
  LetMut(Array[MBind])                  // 可変束縛（複数可）
  Assign(MExpr, MExpr)                  // 変数・Index への代入
  Expr(MExpr)                           // 呼び出し文
  If(MExpr, Array[MStmt], Array[MStmt])
  While(MExpr, Array[MStmt])
  LabeledWhile(String, Array[MStmt])    // lbl~: while true { ... }
  LabeledBlock(String, Array[MStmt])    // lbl~: { ... }
  Return(MExpr?)
}

pub(all) struct MFunc {
  doc : Array[String]                   // "// wasm func #N: name" 等
  name : String
  params : Array[(String, MType)]
  result : MType
  body : Array[MStmt]
}
```

- Phase 4 の `MUnOp` 16 種・`MCmpOp` 20 種は IR の `UnOp`/`CmpOp` と同名。`MBinOp` は
  Add/Sub/Mul/Div/Rem/And/Or/Xor/Shl/ShrS/**ShrU32/ShrU64**/Ne を持つ（unsigned 右シフトは幅で分割し、
  `reinterpret_as_uint` 系の式へ描画）。
- 演算は必ず構造化ノードで表現する。文字列式・生テキストノード（`Raw(String)` 等）を追加しない。
- 診断文字列・識別子・モジュール外枠・ランタイム本体テンプレートは文字列でよいが、関数本体の演算は AST 経由に限る。

### 7.3 Pretty Printer 規約

- 決定論的: 同一 AST から常に同一文字列。インデントは 2 スペース。識別子は Builder が決めた名前をそのまま使う（描画器は改名しない）。
- 優先順位: 二項演算の結合則・優先順位表を Pretty Printer 内に持ち、子の式に必要最小限の括弧を付ける。右結合・比較連鎖には保守的に括弧を付ける。
- 浮動小数点: ビットを失わない表現で描画する（既存の `Float::reinterpret_from_int(bits)` と `(<bits>L).reinterpret_as_double()` に合わせる）。十進小数への変換でビットが変わる場合は使わない。
- 既存の生成コードスタイル（`pub fn ...`, 2 スペースインデント, 末尾改行）を維持し、golden test で固定する。

### 7.4 dump スキーマ v1（Phase 1 で凍結、Phase 6 で float 行を追加）

`--dump-ssa` と `dump(Func)` の出力形式。決定論的であり、同一 IR から常に同一文字列を返す。

平坦関数（Phase 1 の全対象）:

```text
// func #<fidx> <mbt_name>
func params=[i32, i32] results=[i32] locals=[]
  v0: param : i32
  v1: param : i32
  v2 = i32.add v0, v1 : i32
  v3 = const 5 : i32
  v4 = i32.mul v2, v3 : i32
  yield v4
```

- 関数本体の通常出口（fallthrough）は `yield <args>`、明示 `return` は `return <args>`、
  `unreachable` は `unreachable`。
- 構造 op（Phase 2/3 以降に発生。v1 に含める）:

```text
  op pos=3 block entry=[v2] out=[v5]
    region label=L0 params=[i32 : v6] results=[i32 : v7]
      v8 = const 7 : i32
      yield v8
```

- `region` 行は深さ +1 のインデントで、`params`/`results` は「型 : 値 ID」を並べる
  （関数本体領域は `label=fn`）。
- Phase 4 の値行形式（`pos` は表示しない）: `  v<out> = i32.sub v<a>, v<b> : i32` /
  `  v<out> = i32.clz v<a> : i32` / `  v<out> = i32.lt_s v<a>, v<b> : i32` /
  `  v<out> = i32.wrap_i64 v<a> : i32` / `  v<out> = i64.extend_i32_u v<a> : i64`。
  mnemonic は wasm 表記（`i32.rem_s` 等）だが、root の fallback 理由キーは `instr_mnemonic` の表記
  （`i32.extend8s` 等）を使う既知の差がある（stats キー契約は別変更で揃える）。
- Phase 2a の行形式:
  `  init l<idx> -> v<out> : <ty>` /
  `  op pos=<n> local.get l<idx> -> v<out> : <ty>` /
  `  op pos=<n> local.set l<idx> v<val>` /
  `  op pos=<n> local.tee l<idx> v<val> -> v<out>` /
  `  op pos=<n> select v<cond>, v<a>, v<b> -> v<out> : <ty>` /
  `  op pos=<n> drop v<val>`。
  除算は平坦 Bin 行（`  v<out> = i32.div_s v<a>, v<b> : i32`）で描画する。
- 構造 op の行形式（Phase 3 実装で凍結）:
  `  op pos=N block entry=[v..] out=[v..]` / `  op pos=N loop entry=[v..] out=[v..]` /
  `  op pos=N if cond=v<id> entry=[v..] out=[v..]`（直後に then → else の順で `region` 行）/
  `  op pos=N br_if cond=v<id> target=L<n>|fn args=[v..]` / `  op pos=N br_table [L<n>, fn] v<index> <args>` /
  `  op pos=N drop v<val>`。
  入れ子 `region` 行は `    region label=L<n> params=[<ty>:v<id>, ..] results=[..]` で、stateful な関数では
  末尾に ` vp=<n> vr=<n>` を付す（行追加のみ。平坦関数の dump は byte 不変）。
- 終端行は `yield <args>` / `br L<n> <args>` / `br fn <args>` / `br_table [L.., fn] <args>` /
  `return <args>` / `unreachable` を表示する。
- 関数本体の `func` 行は `params`/`results`/`locals` のみ（関数本体に状態・mutable は無い）。
  入れ子 `region` 行は `label`/`params`/`results`（`"<ty>:v<id>"` 形式）のみで、
  `value_param_count`/`value_result_count` は状態の有無が自明でない場合のみ `vp=`/`vr=` を付す。
- スキーマ v1 の変更（行の意味変更）は v2 として独立 PR で行う。行の追加のみの拡張は v1 の範囲とする。

## 8. Lowering 規約（`internal/moon_backend`）

1. 関数シグネチャは Legacy と完全一致: `pub fn {mbt_name}(rt : @rt.Runtime, p_0 : T, ...) -> R`。0 値は `Unit`、複数値はタプル型。呼び出し規約を変えない。
2. 値: 各 `ValueId` を決定的な変数名（`let v_N : T = <expr>`）へ lower する。Phase 1 は平坦な `let` 列。式の復元（使用回数・コスト・深さによる折り畳み）は Phase 11 の `expr`（lower 時の独立計画。Phase 11 時点は既定 OFF、Phase 13 で SSA 経路の既定 ON）として実装する（§12.31）。
3. 領域: `block` はラベル付きブロック + 結果 slot、`loop` はラベル付き `while true` + `continue`/`break`、`if` は文 `if` + 両枝を結果 slot へ。値結果の分岐引数代入は全ソースの一時退避後に書く（並列コピー）。
4. 状態は Backend が可変局所変数（`let mut l_N`）へ lower する。状態引数は各領域入口で受け、`LocalSet`/`LocalTee` が即時に slot を更新する。Loop 先頭の状態 param は slot から読み、Block/If の状態出力も slot から読むため、分岐・出口では状態 slot を書き戻さず値結果 slot だけをコピーする（Phase 12c）。
5. クリーンアップ: 未使用の一時変数・slot を出さない（決定論的 DCE を lower 内で行う）。空の状態運搬は省略可能。
6. 診断: `abort("wasm trap: ...")` の文言は Legacy と同一（テスト・既存利用者の観測対象）。

## 9. モード・フォールバック・統計

### 9.1 公開 API（Phase 14 で Legacy 経路を撤去）

Phase 13 で strict SSA を既定化し、Phase 14 で Legacy 経路・旧文字列 IR・
fallback 切替を撤去した。現在の公開 API は strict SSA のみである。

```moonbit
pub(all) struct SsaOptions {
  simplify : Array[String] // 既定: 全 15 規則。空 = 全パス OFF
}

pub fn SsaOptions::default() -> SsaOptions

pub fn transpile(m : WasmModule, cfg : TranspileConfig) -> TranspileOutput raise TranspileError
// = transpile_with_ssa(m, cfg, SsaOptions::default())

pub fn transpile_with_ssa(
  m : WasmModule,
  cfg : TranspileConfig,
  ssa : SsaOptions,
) -> TranspileOutput raise TranspileError
```

- **撤去したもの**: `SsaMode`（`Legacy`/`SsaOff`/`SsaOn`）、`SsaOptions.mode` / `strict`、
  `TranspileConfig.enable_opt` / `enable_recover`、Legacy emitter（`emitter_func.mbt`）、
  旧文字列 IR（`eval_ir.mbt`）、旧 recovery/loop-store/DCE/opt_range（`recover_expr.mbt` /
  `loop_store.mbt` / `dce.mbt` / `opt_range.mbt`）、`Inline(String)` 等の任意コード文字列ノード、
  CLI の `--ssa` / `--ssa-strict` / `--no-opt` / `--no-recover` / `--recover`。
  共有部分（モジュール計画・到達関数 DCE・runtime/boot/chunk 外枠）は `module_plan.mbt` と
  `emitter_pkg.mbt` に残す。
- **既定**: `SsaOptions::default()` は `simplify = 全 15 規則（r01..r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr）`。
  `transpile` と CLI の既定は strict SSA + 全 15 規則で、不適格関数・Verifier 失敗・
  lower 失敗・不正 Wasm はフォールバックせず `TranspileError`（CLI は非ゼロ終了）にする。
- **CLI**: `--ssa-simplify <none|all|r01,r02,...>`（既定 all）、`--no-dce`（共有の到達関数 DCE）、
  `--override` / `--drop-overridden`、`--dump-ssa <path>`、データ配置・出力先オプションのみ。
  旧切替フラグは不明オプションとして非ゼロ終了する。
- **TranspileConfig**: `mod_name` / `chunk_size` / `external_data_threshold` / `enable_dce` /
  `override_funcs` / `drop_overridden_bodies`。
- **TranspileStats**: `num_imports` / `num_defined_funcs` / `num_dropped_funcs` /
  `num_overridden_funcs` / `num_chunks` / `num_canonical_sigs` / `total_data_bytes` /
  `direct_intra_chunk_calls` / `indirect_cross_chunk_calls` / `ssa_functions` /
  `ssa_op_counts` / `ssa_simplify_applied` / `ssa_simplify_rejected`。旧 `opt_*` /
  `ssa_fallback_*` は撤去した。
- **互換性**: Phase 14 はユーザー承認済みの破壊的変更である（`SsaMode` 等の削除）。
  生成 MoonBit の関数シグネチャ・呼び出し規約・runtime API は維持する。
- **簡約設定（Phase 5〜13）**: `SsaOptions.simplify` は 15 規則の部分集合。
  未知規則名は明示エラー、重複は無視、実行順は固定（§10）。`TranspileStats.ssa_simplify_applied` /
  `ssa_simplify_rejected` は shortlex 順・決定論的。CLI の `ssa_simplify=[...]` は 15 固定順。

### 9.2 関数適格性とエラー診断

- 関数適格性は §5.9 の `ssa_eligibility_reason`（シグネチャ型 `i32`/`i64`/`f32`/`f64`/`v128`・
  結果個数・可変 local の状態運搬・命令ホワイトリスト）で判定する。
- 不適格関数は常に `strict SSA: function #<fidx> is not eligible: <reason>` で拒否する
  （`global.set` to immutable global は `invalid wasm: ...`、alignment 違反は
  `invalid wasm: alignment ...` を優先）。フォールバックは存在しない。
- 走査は無条件終端（`unreachable`/`return`）で打ち切る。到達不能コード内の未対応命令を理由に
  不適格にしない。
- Verifier 失敗・lower 失敗・未対応命令・不正 Wasm は `TranspileError`（CLI は非ゼロ終了）。
  部分出力や途中結果は返さない。
- `ssa_op_counts` のキーは wasm mnemonic（例 `i32.add`）。

## 10. 最適化パス規約

- 各パスは `Func -> Func` の純粋関数として `internal/ssa` 内の独立ファイルに置き、ON/OFF 可能・適用件数・不適用理由を記録する。
- パスの前後で Verifier を実行する。意味保存が自明でないパスは、前提・負例・専用テスト・差分検証を揃え、必要なら形式検証へ依頼する。
- 「意味保存の移行」と「新しい最適化」を同一 PR に混ぜない。新規の簡約規則は、原則として等価性補題の証明後に有効化する（既存規則の機械的移行は未証明範囲を記録）。
- Phase 9 の独立パス（`constprop` / `cse` / `dce` / `range`）は `internal/ssa_pass` に置き、
  既存 `PassConfig` を後方互換に拡張して個別 ON/OFF する（§12.29）。実行順は
  r01 → r02 → r03 → r04 → r05 → constprop → cse → dce → range の固定順。
  DCE はパス前後に Verifier を通し、それ以外の有効パスもパス後に通す。全パス OFF は恒等
  （Verifier も通さない）で、dump・生成コード・`TranspileStats` の簡約配列が従来と完全一致する。
  CLI サマリの `ssa_simplify=[...]` は固定順・0 埋めで表示する（Phase 9 時点は 9 パス、Phase 10/11 で
  14/15 パスへ拡張。現行は §12.31 の 15 キー）。

## 11. テスト・計測

1. **unit/golden**: IR dump・Moon AST 描画・Verifier 正常/負例・パス適用/不適用・決定性（2 回実行で同一）。
2. **差分**: 元 Wasm（Node engine / wasm5）と Legacy・SSA OFF・SSA ON の JS/native/Wasm を比較。戻り値、trap 種類と順序、ホスト呼び出し、メモリ・グローバル、評価回数、最適化件数を検査。
3. **e2e**: 最小関数 fixture を strict SSA で生成し、生成パッケージをビルド・実行して結果をオラクルと比較する（Phase 1 から必須）。
4. **計測**: JS 主要 4 負荷で元 Wasm 比 1.05 以下を目標。ウォームアップ 15・計測 30・最低 3 セット・順序入替・中央値とばらつき。開始時と直前 main に対して 5% 超の再現性ある退行はマージ保留。
5. 期待値を隔離環境で意図的に崩して検査の有効性を確認する（ratchet とは別建て）。

## 12. Phase 0/1 の実装範囲（最初の PR）

**Phase 0（文書 PR）**
- 本契約、命令棚卸し表、基準測定結果、fixture 目録（正常/負例）、移行モード定義。
- 独立レビュー（実装非関与の担当）。コード変更なし。

**Phase 1（実装 PR）**
- Phase 1 ホワイトリスト（7 命令）: `Nop`、`Unreachable`、`Return`、`LocalGet`（パラメータのみ）、`i32.const`、`i32.add`、`i32.mul`。
  `i64.const` は Phase 2/4（i64 型の lower と同時）へ送る。可変 local を含む関数は Phase 1 ではフォールバック（理由統計）。
  適格性は命令だけでなくシグネチャ型（`i32`/`i64` のみ）・結果個数（≤1）・非パラメータ local.get も検査する（§5.9）。
  このホワイトリストが Phase 1 の唯一の正であり、inventory / fixtures の Phase 区分もこれに合わせる。
- `internal/ssa`: `SType`/`ValueId`/`LabelId`/`Region`/`Terminator`/`Op`/`OpKind`/`Func`/Builder/Verifier/dump。
  **構造（`Block`/`Loop`/`If`/`BrIf`/`BrTable` の型と Verifier の構造検査）は Phase 1 に含める**。Builder の構築 API と lower は Phase 2/3。
- `internal/moon_ast`: Phase 1 最小集合（`Unit`/`Int`/`Int64` 型、`Lit`/`Var`/`Bin`、`Let`/`Return`、`MFunc`）と Pretty Printer。`Call`/`MethodCall`/`If`/`Abort` 等は Phase 2 で variant 追加（`callee` は `Expr` としておき破壊的変更を避ける）。
- `internal/moon_backend`: 引数・`i32.const`・`local.get`（不変）・`i32.add`・`i32.mul`・`return`・`unreachable` の lower。
- Root: `SsaOptions`/`transpile_with_ssa`、関数適格性判定（到達不能コードのスキップを含む）、Legacy/SSI 切替、フォールバック統計、`--ssa`/`--ssa-strict`/`--dump-ssa`、wbtest（正常/負例/golden/決定性）。
- e2e: `tools/ssa_e2e`（新規・native 実行）。手書き最小 Wasm を strict SSA で生成 → 生成パッケージを native release ビルド → 実行 → Node engine オラクルと比較。
  Phase 1 では `tools/roundtrip` を変更しない（既存 4140 セルの基準を動かさない）。オラクル核の共有化（`tools/diff_oracle`）は Phase 2 以降の独立 PR。
- 生成フォーマット契約: `funcs.mbt` の関数シグネチャは 1 行の `pub fn f_<digits>(<params>) -> <ret> {` を維持する（`tools/common/codegen.mbt` の `parse_chunk_funcs` が生成物を再パースするため）。
- 合格条件: `moon test --target all`、`moon check --deny-warn`、eval order 回帰、roundtrip smoke が既存と同結果。SSA strict で最小関数が全セル成功。Verifier 負例が期待通り失敗。IR dump golden 一致。フォールバック理由・演算別件数が統計に出る。`tools/ssa_e2e` の e2e が全セル成功し、`--self-check` で検査の有効性を確認する。

### 12.1 Phase 2a（mutable local / select / drop / 除算）

- 対象命令: `local.get`（全 local。不変非パラメータはゼロ値参照）, `local.set`, `local.tee`,
  `select`, `drop`, `i32.div_s/u`, `i64.div_s/u`（トラップ含む）。`if`/`i64.const` は Phase 2b/4。
- `internal/ssa`: `Func.local_inits`、`Effect.writes_local`、`LocalGet/Set/Tee/Select`、`BinOp::I32Div*/*I64Div*`、
  状態写像データフローの Verifier、dump 行。エラーコード `E_SSA_LOCAL_INDEX` / `E_SSA_LOCAL_STATE` /
  `E_SSA_LOCAL_TYPE` / `E_SSA_SELECT_TYPE` / `E_SSA_INIT`。
- `internal/moon_ast`: `LetMut`/`Assign`/`Call`/`If`（式）、`MBinOp::Ne`。`internal/moon_backend`: 可変 local を
  `let mut l_<idx>` で宣言、LocalSet/Tee は代入、Select は `if cond != 0 {...} else {...}`、Div は `@rt.i32_div_*` 呼び出し、
  Drop は no-op（純粋値の let は DCE、トラップする定義は残す）。
- Root 適格性: 可変 local 拒否を撤廃。**宣言 local の型は i32/i64 のみ**（lower の対応型。未使用でも型で拒否）。
- テスト: internal/ssa 98、moon_ast 16、moon_backend 32、root SSA 50、e2e 17 cases/99 cells/self-check 33。
- 送り: 値を返す `if`（Phase 2b）、ホスト副作用（Phase 7）、MIN/-1 trap の e2e 比較（Runtime の trap 文言が
  `div_s` で同一のため、e2e はゼロ除算のみ。MIN/-1 は生成 rt のガード存在を assert）。

### 12.2 Phase 3（構造化制御）

- 対象命令: `block`/`loop`/`if`/`else`/`end`、`br`/`br_if`/`br_table`（Block/If = 脱出、Loop = continue、
  関数ラベル = Return/BranchTarget::Function）。多値ブロック（params/results）、入れ子、早期 return、
  到達不能、状態 join/loop 運搬。
- IR: `OpKind::{Block,Loop,If,BrIf}`、`Terminator::{Br,BrTable}` を構築・lower。状態は領域 params/results
  として運搬し、出口の状態部分は現在の状態写像値と identity。If の then/else は同一 LabelId を共有。
- Verifier: design §6.1 の完全化（分岐型/状態 identity、If 両枝 join、Function ターゲットの状態 arity、
  共有 If ラベル、非 body ラベルの必須性）。
- AST/lower: ラベル付き block / `while true` ループ / if 式、break/continue、多値タプル、値結果 slot への
  コピー（状態 slot は LocalSet/Tee で即時更新し、分岐・出口ではコピーしない）。多値**関数**結果は `tools/common/codegen.mbt` の再パース契約（Phase 7-multi で
  括弧付きタプル戻り型に対応済み）により Phase 7-multi で解放した。
- テスト: internal/ssa 163、moon_ast/printer 20・lower 70、root SSA 61、e2e 32 cases/189 cells/self-check 63。
- 送り: 構造制御をまたぐ最適化（Phase 9-11）、多値関数結果の解放（codegen 追随後）。

### 12.3 Phase 4（i32/i64 全算術）

- 対象: i32/i64 の add/sub/mul/div_s/div_u/rem_s/rem_u/and/or/xor/shl/shr_s/shr_u/rotl/rotr（30）、
  clz/ctz/popcnt/eqz/wrap/extend（16）、比較 20、`i64.const`。計 65 命令。
- IR/AST/Verifier/dump/lower に上記を追加。`rem_s(MIN,-1)=0`（trap しない）・`div_s(MIN,-1)` trap・
  シフト量 mod 幅を rt ヘルパと Legacy 意味で保証。
- root: 65 命令をホワイトリスト化し、未対応命令の代表を `f32.const` に変更。
- テスト: internal/ssa 196、moon_ast 27、moon_backend 86、root SSA 78、e2e 42 cases/290 cells/self-check 136。
- 既知の差: stats/fallback キーは `instr_mnemonic` 表記（`i32.extend8s`）、dump は wasm 表記（`i32.extend8_s`）。
  統一は stats キー契約の変更として別 PR で行う。

### 12.4 Phase 5（R01-R05 簡約規則）

- 新規 `internal/ssa_pass`: `PassConfig`（R01-R05 個別）、`simplify(Func, config) -> SimplifyResult`、
  決定論・適用回数/拒否理由・パス後 Verifier。**新規 value/op を生成しない**（既存 op の差し替え/同型値への置換のみ）。
- 規則: R01 `popcnt(zext32)`、R02 `wrap(extend)`、R03 eqz 双対/二重補元、R04 シフト量（定数・マスク・wrap）、
  R05 上位32ゼロの `extend_u(wrap(x))`。適用条件・不適用理由・根拠補題を各規則に明記。
- 証明: `internal/lemmas/p5` に 15 補題、`moon prove` 27 goals（CI ratchet 27）。未証明（R03②の bitwise、
  R04②の and マスク、R05 構文 witness の含意）は未証明と明記。
- Root: `SsaOptions.simplify` / `--ssa-simplify` / 統計。Phase 5 時点は既定 OFF で従来とバイト一致（Phase 13 で SSA 経路の既定 ON）。ON は e2e の
  ON/OFF/oracle 3 者比較（69 cases / 928 cells / self-check 244）で検証。
- 送り: R01 clz/ctz（新規定数合成が必要）、R03 単発 `xor(x,-1)`（not op 不在）、R04 非ゼロ定数シフト
  （Phase 9 の定数/代数簡約）、値 ID compaction（独立パス）。

### 12.5 Phase S2（v128 の受け渡しと整数 lane 操作・SIMD トラック）

- v128 を関数の**引数・戻り値・local（可変含む）・select** で受け渡せる。v128 global は Phase 7
  （global の SSA 移行）まで両モードで明示 `TranspileError`。Legacy は v128 型を使う到達関数も拒否する。
- 整数 lane 23 命令（splat 4 / extract 6 / replace 4 / bitmask 4 / any_true 1 / all_true 4）を decode → SSA →
  `@simd.*` lower。lane 即値は 1 バイトで範囲外は decode エラー。
- Instr の S1 `I32x4ExtractLane(lane)` は `V128ExtractLane(shape, lane)` に統一（decode 0x1B は shape=I32x4）。
  このため S1 の decode テスト 1 件・「v128 local 未対応」テスト 1 件・B12 の Legacy フォールバック期待を
  S2 仕様へ更新した（他は加算のみ）。
- 検証: e2e E42（v128 引数→local→xor→戻り、runner が v128 を構築）と E43（23 命令のチェックサム）を
  Node engine と比較。wbtest A42-A47。

### 12.6 Phase 6（f32/f64 全命令）

- 定数 2・比較 12・単項 14・二項 14・変換 22 の計 64 命令を SSA strict → MoonBit lower。
- 定数はビット保持（`Float::reinterpret_from_int` / `(<bits>L).reinterpret_as_double`）で NaN payload・-0.0 を保存。
  abs/neg/copysign/min/max/nearest/ceil/floor/trunc は Legacy と同じ `@rt.*` ヘルパ、add/sub/mul/div/sqrt は
  MoonBit の Float/Double 演算。trunc 変換は Legacy と同じ helper で trap（語彙は Legacy の `wasm trap:` に一致）。
- `UnOp::may_trap` を導入（trunc 8 種）。未使用でも trap を DCE しない。float 値生成 op は `nan=true`（**将来の定数折り畳み・最適化のための契約**。Phase 6 時点では flag の設定と
  テストのみで、折り畳みを実装する Phase 9 以降の消費者は未実装）。
  簡約パス R03 は float 比較を書き換えない（NaN で dual が成立しないため）。
- 検証: e2e E44/E45（非 NaN はビット一致、NaN は種別、trunc trap）。wbtest A50-A53（dump/生成/変換、SSA と Legacy の
  式正規化比較、非 strict フォールバック不変）。A52 の比較契約は「シグネチャはバイト一致、式は `l_N→p_N` と
  外側括弧 1 段の正規化で一致、slot/let 構造は対象外」（Legacy は `let mut s_*` 経由のため全文一致は不可）。

### 12.7 Phase 7 の前提（メモリ効果モデル）

Phase 7（memory/global/table/call/多値）と S3 は `docs/ssa/memory-effects.md` の共通モデルに従う。
Load/Store の IR・`may_trap`+read/write 効果・既存 pos 順序によるパリティ・ambient な `rt.mem`・Legacy と同じ
bounds/trap 語彙を前提とし、基本 load/store と `v128.load/store` の検証後に S3 へ進む。

### 12.8 Phase 7-memory-1（基本 load/store 23 命令）

- `LoadKind` 14 / `StoreKind` 9、`MemArg { align, offset }`（offset は u32 ビット保持、memory 0 のみ）。
- すべて `may_trap` + read/write の効果。既存の DFS pos 単調と Verifier で順序を保証し、DCE/簡約パスは触らない。
- lower は Legacy と同形 `rt.mem.load_*(@rt.mem_addr(addr, offset))` / `rt.mem.store_*(...)`。offset=0 でも
  `mem_addr` を残す（上限検査が Legacy より厳密）。bounds/trap 語彙は Legacy と同じ。
- root: memory 0 かつ multi-memory/memory64 でない場合のみ適格。`memory.size/grow`・bulk・table/call/global は
  従来ゲートのまま（Phase 7 後続）。非 strict の Legacy フォールバック方針は不変。
- 検証: e2e E46/E47（109 cases / 1210 cells / self-check 402）、wbtest A60-A63。O1（4GiB）は未対応のまま明記。
- 設計詳細は `docs/ssa/memory-effects.md`。

### 12.9 S3a（v128.load / v128.store）

- 0xFD 0x00 / 0x0B + memarg。16B 幅で `Memory::check_v128`（`byte_len - 16`、u32 比較）が境界検査し、
  `@simd.v128_load/store(rt.mem.data, check_v128(@rt.mem_addr(addr, offset)))` を生成する。
  OOB は Legacy と同じ `wasm trap: out of bounds memory access`。offset は u32 ビット、非アライン許容。
- 効果は Phase 7 の Load/Store と同一（`may_trap` + read/write、既存 pos 順序、DCE/簡約対象外）。
  Legacy は 2 命令を明示 `TranspileError`。
- 検証: e2e E48（16B LE・offset・非アライン・最終有効位置 65520・1B 超過 65521・offset 0x80000000・
  未使用 load/store の trap 保持・addr→val 順・load/store 順序・部分 store 不変）、wbtest A64/A65。
- S3b で残り 20 命令を追加: 拡張 load 6（load8x8 / load16x4 / load32x2 の s/u、すべて 8B 読み）、
  splat 4（1/2/4/8B）、zero 2（4/8B）、lane load/store 8（幅 1/2/4/8B、lane 数 16/8/4/2）。
  幅ごとに `Memory::check_bytes(addr, width)` で境界検査し、`@simd.v128_load*` / `v128_store*_lane` へ lower。
  lane 系は `OpKind::LoadLane(kind, memarg, lane, addr, vec, out)` / `StoreLane(kind, memarg, lane, addr, vec)`。
  検証: e2e E49（153 cases / 1549 cells / self-check 586）、wbtest A66-A68。これで S3 の 22 命令が完了。
- O1（4GiB 超未対応）は Phase 7 のまま。

### 12.10 S4 前確認（v128 の構造化制御値）

- `ssa_region_type_ok` に `V128` を追加し、block/loop/if の **パラメータ・結果型**に v128 を許可した
  （S2 の lower は型付き結果 slot `rs_*_N : V128` を実装済み。Phase 6 で f32/f64 は許可済み）。
- `type:v128` ゲートは撤廃。ref 型のゲートは不変。
- 検証: wbtest A69（block 結果 + br 0、if then/else）、A70（loop param/result + br_if backedge）、
  e2e E50（v128 を block/if/loop で運搬し extract_lane で値比較、Node engine 一致）。
- 既知の型ゲートはこれで解消。S4 本実装（整数演算・shuffle/swizzle/bitselect）の前提が整った。

### 12.11 S4a（v128 論理・bitselect・shuffle/swizzle 7 命令）

- 追加: `v128.not` / `v128.and` / `v128.andnot` / `v128.or` / `v128.bitselect`（(a&mask)|(b&~mask)）、
  `i8x16.shuffle`（16 lane 即値 0..31）、`i8x16.swizzle`（index >= 16 は 0）。
- IR: `UnOp::V128Not`、`BinOp::V128And/V128AndNot/V128Or/I8x16Swizzle`、
  `OpKind::V128Bitselect(a, b, mask, out)`、`OpKind::I8x16Shuffle(lanes : Array[Int32], a, b, out)`。
  すべて pure（`may_trap=false`、movable、DCE 可能）。Verifier は V128 型と shuffle lane 0..31。
- lower: `@simd.v128_not` / `v128_and_` / `v128_andnot` / `v128_or_` / `v128_bitselect` /
  `i8x16_shuffle(a, b, i0..i15)` / `i8x16_swizzle`。Legacy は 7 命令を明示エラー。
- 検証: e2e E51（logic / bitselect / shuffle / swizzle、順序依存チェックサム、engine 一致）、wbtest A71-A73。
- inventory 54/236。


### 12.12 S4b（i8x16 整数演算 17 命令）

- 追加: `i8x16.abs/neg/popcnt`、`i8x16.shl/shr_s/shr_u`、`i8x16.add/add_sat_s/add_sat_u`、
  `i8x16.sub/sub_sat_s/sub_sat_u`、`i8x16.min_s/min_u/max_s/max_u`、`i8x16.avgr_u`。
- IR: `UnOp::I8x16Abs/Neg/Popcnt`、`BinOp::I8x16*` 11 種、`OpKind::V128Shift(ShiftKind, shift, vec, out)`
  （`ShiftKind { Shl; ShrS; ShrU }`、スタック順 [vec, i32]）。pure（may_trap=false、movable、DCE 可能）。
  shift count の `& 7` は core simd library の実装内で行われ、lower は i32 をそのまま渡す。
- lower: `@simd.i8x16_abs/neg/popcnt(v)`、`@simd.i8x16_shl/shr_s/shr_u(v, s)`、二項 11。
  Legacy は 17 命令を明示エラー。
- 検証: e2e E52（6 cases、trap なし、engine 一致）、wbtest A74-A76。inventory 71/236。

### 12.13 S4c（整数比較 36 命令）

- i8x16/i16x8/i32x4 の eq/ne/lt_s/lt_u/gt_s/gt_u/le_s/le_u/ge_s/ge_u（各 10）、i64x2 の符号付き 6
  （eq/ne/lt_s/gt_s/le_s/ge_s）。0xFD の 0x23-0x40、0xD6-0xDB。
- IR: `V128CmpKind`（36 値、`name()`=wasm mnemonic 全体）、`OpKind::V128Cmp(kind, a, b, out)`。
  pure（may_trap=false、movable、DCE 可能）。**結果は V128 の lane マスク**（全ビット 1/0、int 化しない）。
  dump は `v3 = i8x16.lt_s v0, v1 : v128`。
- lower: `@simd.<shape>_<op>(a, b)`（全 API が `(V128, V128) -> V128`）。Legacy は 36 命令を明示エラー。
- 検証: e2e E53（4 cases、s/u 境界、マスク全ビット 1/0、engine 一致）、wbtest A77-A79。inventory 107/236。

### 12.14 S4d（i16x8 整数演算 18 命令）

- 追加: `i16x8.abs/neg`、`i16x8.q15mulr_sat_s`、`i16x8.shl/shr_s/shr_u`、
  `i16x8.add/add_sat_s/add_sat_u`、`i16x8.sub/sub_sat_s/sub_sat_u`、`i16x8.mul`、
  `i16x8.min_s/min_u/max_s/max_u`、`i16x8.avgr_u`。
- IR: `UnOp::I16x8Abs/Neg`、`BinOp::I16x8*` 13 種、`OpKind::V128Shift(ShiftShape, ShiftKind, shift, vec, out)`
  （`ShiftShape { I8x16; I16x8 }`、i8x16 の既存 dump は不変）。pure（movable、DCE 可能）。
  shift count の `& 15` は core simd library 内で行い、lower は i32 をそのまま渡す。
- lower: `@simd.i16x8_abs/neg/q15mulr_sat_s`、`@simd.i16x8_shl/shr_s/shr_u(v, s)`、二項 13。
  Legacy は 18 命令を明示エラー。
- 検証: e2e E54（8 cases、trap なし、engine 一致）、wbtest A80-A82。inventory 125/236。

### 12.15 S4e（i32x4 / i64x2 整数演算 20 命令）

- i32x4 12: abs/neg/shl/shr_s/shr_u/add/sub/mul/min_s/min_u/max_s/max_u。
  i64x2 8: abs/neg/shl/shr_s/shr_u/add/sub/mul（i64x2 に min/max/sat は仕様上ない）。
- IR: `UnOp::I32x4Abs/Neg/I64x2Abs/Neg`、`BinOp::I32x4*` 7・`I64x2Add/Sub/Mul`、
  `ShiftShape` に `I32x4`/`I64x2` を追加。pure（movable、DCE 可能）。
  shift count のマスクは core simd library 内（i32x4 `& 31`、i64x2 `& 63`）。
- lower: `@simd.i32x4_abs/neg/shl/shr_s/shr_u/add/sub/mul/min_s/min_u/max_s/max_u`、
  `@simd.i64x2_abs/neg/shl/shr_s/shr_u/add/sub/mul`。Legacy は 20 命令を明示エラー。
- 検証: e2e E55（13 cases、trap なし、engine 一致）、wbtest A83-A85。inventory 145/236。

### 12.16 S4f（narrow / extend / extmul / extadd_pairwise / dot 33 命令）

- narrow 4（i8x16.narrow_i16x8_s/u、i16x8.narrow_i32x4_s/u）、extend 12、extmul 12、extadd_pairwise 4、
  i32x4.dot_i16x8_s 1。narrow の `_u` は入力を符号付きとして 0..max に飽和する（core simd 実装で確認）。
- IR: `V128NarrowKind`(4) / `V128ExtendKind`(12) / `V128ExtMulKind`(12) / `V128ExtAddKind`(4)、
  `OpKind::V128Narrow(kind, a, b, out)` / `V128Extend(kind, v, out)` / `V128ExtMul(kind, a, b, out)` /
  `V128ExtAddPairwise(kind, v, out)` / `V128Dot(a, b, out)`。入出力 V128、pure（movable、DCE 可能）。
- lower: `@simd.<mnemonic の . を _ に>`（2 入力 `(a, b)`、1 入力 `(v)`）。Legacy は 33 命令を明示エラー。
- 検証: e2e E56（11 cases、trap なし、engine 一致）、wbtest A86-A88。inventory 178/236。
- 残り 58 命令は S5（f32x4/f64x2 の演算・比較・丸め・変換、i32x4.trunc_sat_* 4 を含む）。

### 12.17 S5a（f32x4 / f64x2 演算・丸め・splat/lane 36 命令）

- splat 2、extract_lane/replace_lane 4（lane 0..3 / 0..1）、arith 22（abs/neg/sqrt/add/sub/mul/div/min/max/pmin/pmax）、
  rounding 8（ceil/floor/trunc/nearest、nearest は ties-to-even）。
- IR: `F32x4Splat/F64x2Splat`、`F32x4ExtractLane/F64x2ExtractLane`、`F32x4ReplaceLane/F64x2ReplaceLane`、
  `F32x4Un/F64x2Un`、`F32x4Bin/F64x2Bin`。pure（may_trap=false、movable）だが NaN/丸めのため R01-R05 対象外。
  min/max は NaN 伝播と ±0 のビット OR/AND、pmin/pmax は第 1 オペランド優先（core simd 実装で確認）。
- lower: `@simd.f32x4_splat(x)`、`@simd.f32x4_extract_lane(v, lane)`、
  `@simd.f32x4_replace_lane(v, x, lane)`（API は value, replacement, lane の順）、arith/rounding 各 API。
  Legacy は 36 命令を明示エラー。
- 検証: e2e E57（8 cases、NaN は NaN 性・非 NaN はビット一致で engine 比較）、wbtest A89-A91。inventory 214/236。

### 12.18 S5b（f32x4 / f64x2 比較・変換 22 命令、236/236 達成）

- 比較 12（eq/ne/lt/gt/le/ge、結果は V128 lane マスク、NaN は eq/lt/gt/le/ge 偽・ne 真）、
  demote/promote 2（f32x4.demote_f64x2_zero は上位 2 lane 0、f64x2.promote_low_f32x4 は下位 2 lane）、
  convert 4、trunc_sat 4（trap なし、NaN→0、±inf 飽和、`_u` は負値→0、f64x2 系は上位 2 lane 0）。
- IR: `FloatCmpOp`(6)・`V128ConvertKind`(10)、`OpKind::F32x4Cmp/F64x2Cmp/V128Convert`。pure（movable）、
  NaN/丸めのため R01-R05 対象外。
- lower: `@simd.f32x4_eq` 等 12、`@simd.f32x4_demote_f64x2_zero` 等 10。結果は V128 のまま。
  Legacy は 22 命令を明示エラー。
- 検証: e2e E58（8 cases）、wbtest A92-A94。inventory 236/236（未実装 0）。
- 既知の toolchain 問題: native `--release` の `i32x4.trunc_sat_*` 定数伝播（`docs/simd/constraints.md` §7）。
  E58 の trunc_sat 2 ケースは実行時値化で回避。S6 公式テストでは target 別に切り分ける。

### 12.19 Phase 7-global（scalar / v128 global の SSA 対応）

- IR: `OpKind::GlobalGet(gidx : Int32, ty : SType, out)` / `GlobalSet(gidx : Int32, ty : SType, val)`。
  型は I32/I64/F32/F64/V128 のみ（参照型は TypeMismatch）。設計 §4.3 の `GlobalGet(Int, ValueId)` を
  型付きに拡張したもの。Builder: `global_get(gidx, ty)` / `global_set(gidx, ty)`。
  効果: get は `reads_global`、set は `writes_global`、どちらも `orders_ops=true`・`may_trap=false`・`nan=false`。
  DCE は未使用 GlobalGet のみ削除可、GlobalSet は削除不可。R01-R05 は get/set を書き換えない。
- Verifier: get の out 型 == ty、set の val 型 == ty。dump は
  `v2 = global.get 0 : i32` / `store global.set 0 value=v2 : i32`。
- Root: 定義 global（スカラー + v128）を SSA 適格に。imported global は不適格理由 `global-import`、
  参照型 global は `global-type:<name>`、範囲外は `global.get@<idx>`、immutable への set は
  `global-immutable-set:<gidx>`（SSA 経路で明示エラー）。v128 global を get/set する関数は非 strict でも
  Legacy フォールバック禁止。Legacy の v128 global は `SIMD requires --ssa=on: ...` で明示エラー。
  S2 の「v128 global 未対応」ゲートは撤廃。
- Lower/emitter: `rt.g_N` 参照と `rt.g_N = value` 代入。v128 global は `Runtime` の `g_N : V128`、
  `v128.const` 初期化を `@simd.i32x4_const(...)` でビット保持し、`rt/moon.pkg` と `boot/moon.pkg` に必要な
  `@simd` import / experimental オプションを v128 global があるときだけ追加。Snapshot の V128 直列化も追加。
- 検証: e2e E59（6 cases、scalar/v128 global、Node engine 一致）、wbtest A95-A97。
- S6 再実測（main + 本 PR、`--ssa on --target native --check-negative`、spec_runner の boot/moon.pkg 重複追加も冪等化）:
  58 ファイル・307 module blocks で Transpile/Compile **305/307**、assert_return **24,080/24,281**、trap **54/54**、
  overall **24,134/24,335**。v128 global 起因の失敗は解消（S6a 基準 299/307・23,952 から +6 module・+128 assert）。
  残りは直接 call 2 module（25 assert、Phase 7-call）、sNaN quieting 4 module（176 assert、SIMD 意味論）、
  assert_invalid 621 件（validation 層）で、それぞれ別 PR。詳細は `docs/simd/s6.md`。

### 12.21 S6b（SIMD sNaN quieting・pmin/pmax・neg の意味論修正）

- `f32x4/f64x2.min/max` と `ceil/floor/trunc/nearest` の結果を `_w2m_quiet_f32x4` / `_w2m_quiet_f64x2`
  で包み、signaling NaN lane に quiet bit を OR する（非 NaN・±0・qNaN のビットは不変）。
- `pmin/pmax` は `f32x4/f64x2.lt/gt` + `v128.bitselect` のヘルパ、`neg` は符号ビット XOR のヘルパで実装し、
  JS target の core simd の sNaN quiet 化を回避して全 target で仕様一致にする。
- ヘルパは chunk の funcs に呼び出しが残るときだけ固定順（f32 quiet → neg → pmin → pmax →
  f64 quiet → neg → pmin → pmax）で先頭に追加し、`@simd` import は追加後の本文で判定する。
- `tools/spec_runner`: v128 期待値の f32/f64 lane は Float 抽出をやめ整数 lane 抽出でビット比較する
  （JS の Float 取り出しは sNaN を quiet 化して誤判定になるため）。
- 検証: e2e E60（4 cases）、wbtest 追加・既存 golden 更新、S6 再実測（native 24,256/24,281、js 24,255/24,281、
  trap 54/54、8 ファイルの both 実行で target diff 0）。

### 12.21 S6b（SIMD sNaN quieting・pmin/pmax・neg の意味論修正）

- `f32x4/f64x2.min/max` と `ceil/floor/trunc/nearest` の結果を `_w2m_quiet_f32x4` / `_w2m_quiet_f64x2`
  で包み、signaling NaN lane に quiet bit を OR する（非 NaN・±0・qNaN のビットは不変）。
- `pmin/pmax` は `f32x4/f64x2.lt/gt` + `v128.bitselect` のヘルパ、`neg` は符号ビット XOR のヘルパで実装し、
  JS target の core simd の sNaN quiet 化を回避して全 target で仕様一致にする。
- ヘルパは chunk の funcs に呼び出しが残るときだけ固定順（f32 quiet → neg → pmin → pmax →
  f64 quiet → neg → pmin → pmax）で先頭に追加し、`@simd` import は追加後の本文で判定する。
- `tools/spec_runner`: v128 期待値の f32/f64 lane は Float 抽出をやめ整数 lane 抽出でビット比較する
  （JS の Float 取り出しは sNaN を quiet 化して誤判定になるため）。
- 検証: e2e E60（4 cases）、wbtest 追加・既存 golden 更新、S6 再実測（native 24,256/24,281、js 24,255/24,281、
  trap 54/54、8 ファイルの both 実行で target diff 0）。

### 12.20 Phase 7-call（直接呼び出しの SSA 対応）

- IR: `OpKind::Call(func_idx : Int32, sig_id : Int32, slot : Int32, param_types : Array[SType],
  result_types : Array[SType], args : Array[ValueId], results : Array[ValueId])`。当初の型は
  I32/I64/F32/F64/V128・結果 0/1 個（多結果は Verifier が `E_SSA_UNSUPPORTED_SHAPE`、Builder は
  TypeMismatch）だったが、Phase 7-ref で参照型、Phase 7-multi で多値結果を解放した（§12.27）。
  Builder は `call(func_idx, sig_id, slot, params, results)`（args を右から pop、results を push）。
- 効果: `calls`・`may_trap`・`reads_memory`・`writes_memory`・`reads_global`・`writes_global`・
  `reads_table`・`writes_table`・`host_reentry`・`nan` = true（任意の callee の保守的効果。`orders_ops=true`）。
  DCE 不可、R01-R05 非書換え。dump は `v3 = call 5 : (v128, v128) -> v128` / `call 5 : (i32) -> ()`。
- Root: 定義関数への直接 `call` を SSA 適格に（当初 sig の型が 5 種・結果 0/1。imported・参照型・
  多値結果は後続 Phase で解放）。`ModulePlan.funcs[callee]` の `sig_id` / `slot_in_sig` を渡す。
  当初は `call_indirect@<idx>` / `call-import` / `multi-value-result` /
  `call-param-type:<name>` / `call-result-type:<name>` で不適格にしていた。
  v128 シグネチャの定義関数への直接 call は非 strict でも Legacy フォールバック禁止。
- Lower: `(rt.fn_sig_<sig_id>[<slot>])(rt, args...)`。0 結果は式文、未使用 1 結果は `let _ = ...`、
  1 結果は let 束縛。引数は左から右の順。printer は callee が Var 以外のとき括弧で包む。
  Phase 12 (P10-5, §12.32) 以降、同一 chunk の非 override 定義関数へは直接
  `f_<func_idx>(rt, args...)` に lower する。cross-chunk / imported / override 対象だけが
  上記の `rt.fn_sig_*` 経路のまま（override の差し替えと chunk 間の登録テーブルを維持）。
- 検証: e2e E61（9 cases: 5 型、void 順序、global/mem、再帰、引数順、未使用結果、trap 伝播 2 種、v128 call）、
  wbtest A98-A100。Phase 12 で E61/E63 の静的期待値を直接 `f_N(rt, ...)` 形へ更新し、
  cross-chunk が `fn_sig` 経路に残ることを A98-A100 の直後で固定した。
  S6 SIMD spec 再実測（main + 本 PR、`--ssa on --target native`）:
  307 module blocks 中 Transpile/Compile **306/307**、assert_return **24,261/24,281**、trap **54/54**、
  overall **24,315/24,335**。残り 20 assert は `call_indirect` の 1 module（次 PR）。

### 12.22 Phase 7-indirect（call_indirect の SSA 対応）

- IR: `OpKind::CallIndirect(table_idx, type_idx, sig_id, param_types, result_types, index, args, results)`。
  `index` は I32。当初の型は I32/I64/F32/F64/V128・結果 0/1（多結果は `E_SSA_UNSUPPORTED_SHAPE`、
  参照型は TypeMismatch）だったが、Phase 7-ref/table と Phase 7-multi で解放した（§12.26/12.27）。
  Builder は `call_indirect(table_idx, type_idx, sig_id, params, results)`（Wasm のスタック `[args..., index]` を
  index → args の順に pop）。効果は Call と同じ保守的モデル（calls/may_trap/memory/global/table/host_reentry/nan、
  `orders_ops=true`）。DCE 不可、R01-R05 非書換え。dump は `v4 = call_indirect 0 type=2 : (v128) -> v128` /
  `call_indirect 0 type=2 : (i32) -> ()`。
- Root: 当初は table が `m.tables` の範囲・non-imported・funcref、typeidx が `m.types` の範囲、
  `plan.type_to_sig[typeidx]` の canonical sig が 5 型・結果 0/1 のとき SSA 適格だった。現在は
  imported table・参照型シグネチャ・多値結果も適格で、理由キーは `call_indirect@<idx>` と
  `call_indirect-table-type:<name>`（§12.26/12.27）。
  v128 シグネチャの間接呼び出しは SSA 適格（別理由で不適格時は非 strict も Legacy フォールバック禁止）。
- Lower: 明示 bounds check（`index.reinterpret_as_uint() >= rt.tables[tidx].length()` なら
  `abort("wasm trap: out of bounds table access")`）→ `rt.table_get` → 未初期化 `-1` なら
  `abort("wasm trap: uninitialized table element")` → `rt.func_packed` → `(_ci_p >> 20) != sig_id` なら
  `abort("wasm trap: indirect call type mismatch")` → `(rt.fn_sig_<sig_id>[_ci_p & 1048575])(rt, args...)`。
  0 結果は式文、未使用 1 結果は `let _ = ...`。引数・index の評価順は Wasm どおり args → index。
- 検証: e2e E62（9 cases: 5 型、v128、引数順、再帰、global/mem callee、trap 4 種）、wbtest A101-A103。
  モジュール宣言の table/elem は既存の `register_all` が初期化し、SSA 経路でもそのまま動く。
- S6 SIMD spec 再実測（main + 本 PR、`--ssa on --target native`）: 307/307 modules、assert_return
  **24,281/24,281**、assert_trap **54/54**、OVERALL **24,335/24,335**（100%）。js は 24,280/24,281（既知差分 1）。
  残りは assert_invalid 669 件中 621 件の受理（validation 層、別 PR）。

### 12.23 Phase 7-validation（S6 の assert_invalid を拒否する検証層）

- `ssa_validate_module(m, plan, strict)` を新規 `ssa_validate.mbt` に追加し、`transpile_with_ssa` の
  `SsaOn`/`SsaOff` 経路で **plan 構築後・DCE/emission 前** に全定義関数（`m.codes` 全件、到達不能・未使用関数を含む）
  を関数索引昇順で検証する。Legacy 経路は不変（検証対象外）。
- 関数ごとの順序: alignment 全走査 → `ssa_eligibility_reason` → 適格なら Builder で検証構築
  （`new_with_mutable_locals` → `ssa_build_instrs` → `fallthrough` → `finish`、simplify/verify/統計なし）/
  不適格なら `global-immutable-set:` → strict は `strict SSA: ...` → 非 strict は local 索引スキャン。
- 検証内容:
  1. alignment: 全 Load/Store/LoadLane/StoreLane の `MemArg.align` ≤ 自然 alignment exponent（幅 1/2/4/8/16 → 0..4）、
     block/loop/if 再帰と到達不能コードも走査。
  2. 型・スタック: 適格関数を SSA Builder で検証構築。型不一致・スタック不足・arity を BuildError から変換。
  3. 関数末の extra stack: 検証構築の `fallthrough` 後に `stack.length() == results.length()` を厳密検査
     （`return` の余剰値は Wasm の規則どおり許容、既存 `fallthrough` の内部テスト契約は不変）。
  4. unknown local: 不適格関数の非 strict と、適格関数の到達不能コード（終端命令以降）を含む all 走査で
     local 索引を検査する。
- エラー文言（すべて `TranspileError`）:
  - `invalid wasm: SSA build failed: <BuildError> (function #N)`（型不一致・スタック不足・extra stack 等）
  - `invalid wasm: alignment must not be larger than natural alignment: <mnemonic> align=<u32> (natural max <指数>) (function #N)`
  - `invalid wasm: unknown local <idx> (locals = <n>) (function #N)`
  - 既存の `invalid wasm: global.set to immutable global (...)` を維持。
- 検証: wbtest A104-A107（未使用関数の DCE 前検証、extra stack、全 45 memory kind の alignment、unknown local）。
  SIMD spec `--ssa on|strict` で **assert_invalid 669/669**（decode-reject 48 + transpile-reject 621、fail 0）、
  内訳は decode lane 48 / type mismatch 600 / alignment 20 / unknown local 1。positive は 307/307・
  24,281/24,281・54/54 で不変。`--ssa off`（Legacy）は 48/669 のまま対象外。
- 既知の制限（S6 には影響しない。後続で拡張）: block/loop/if の end で余分スタックを残す不正は未検出、
  到達不能命令（return/br/unreachable 以降）の型・スタック不正は設計 §5.5 の break により未検証、
  SSA 不適格関数は alignment と local 索引のみ検査、alignment スキャンは eligibility より先。

### 12.24 SIMD S7b（`rt.mem.data` のローカル束縛）

- SSA の lower は v128 系メモリ AST（`LoadKind` の `V128Load*` 13 種、`StoreKind::V128Store`、
  `LoadLane`/`StoreLane`）を含む関数で、**関数本体先頭**（既存 local の `let mut` 宣言の後）に
  メモリのデータ配列を束縛する。
  - Call/CallIndirect を含まない関数: `let _w2m_mem_data = rt.mem.data`（immutable）。
  - Call/CallIndirect を含む関数: `let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data` とし、
    各 Call / CallIndirect を lower した文の直後（結果使用・未使用・0 結果・if/loop/block 内のその位置）に
    `_w2m_mem_data = rt.mem.data` を出力して再読込する。callee や Legacy フォールバック callee の
    `memory.grow` が data 配列を差し替えても後続の v128 メモリが新配列を読む。
- Printer は `@simd.v128_load*` / `@simd.v128_store*` / lane の第 1 引数のみ `_w2m_mem_data` に変更。
  `rt.mem.check_v128` / `check_bytes` / `@rt.mem_addr`、スカラー `rt.mem.load_*` / `store_*` は不変。
  v128 メモリ式を含まない関数は束縛・再読込を出さず従来とバイト同一。
- 動機: 式ごとに `rt.mem.data` を読み直すと FixedArray の RC 増減とフィールド再読込がアクセスごとに
  入り、S7 ベンチマークで約 1.7–3.0 倍の速度差になっていた（docs/simd/s7.md）。
- `@moon_ast.MType` に `FixedArrayByte`（`FixedArray[Byte]` 描画）を追加（mutable 束縛の型注釈用）。
- 検証: wbtest A108（6 tests: immutable/mutable、call/call_indirect 直後の再読込、v128 非含有関数の不変、
  同一関数内 memory.grow 後の再読込）、lower_wbtest、e2e E63 4 cases（call-free ループ、grow callee 経由の
  call/call_indirect 後再読込、Node engine オラクル一致、4 target check/実行一致）。
- 制限（§12.25 で解消済み）: この節の実装時点では SSA IR に `MemoryGrow` が無く、同一関数内
  `memory.grow` は不適格・再読込トリガは Call/CallIndirect のみだった。Phase 7-bulk（§12.25）で
  MemoryGrow を追加し、同一関数内 grow 後も再読込する。E63 の grow callee 3 cases も strict SSA
  2 関数へ更新した。offset 0 の `@rt.mem_addr` 省略と BCE は行わない（S9/S10 の候補）。

### 12.25 Phase 7-bulk（memory.size/grow と bulk memory）

- IR: `MemorySize(memidx, out)` / `MemoryGrow(memidx, delta, out)` /
  `MemoryInit(dataidx, memidx, dst, src, len)` / `DataDrop(dataidx)` /
  `MemoryCopy(dst_mem, src_mem, dst, src, len)` / `MemoryFill(memidx, dst, val, len)`。
  memidx は memory 0 固定（`ssa_memory_gate` + memidx==0、非 0 は `multi-memory`）。
  Builder は Wasm のスタック順（dst, src, len / dst, val, len）を右から pop する。
- 効果: `memory.size` は `reads_memory`（順序固定、未使用なら DCE 可）、`memory.grow` は
  `writes_memory`（trap せず失敗は -1、DCE 不可）。`memory.init` / `memory.copy` は
  `may_trap` + 読み書き、`memory.fill` は `may_trap` + 書き込み、`data.drop` は
  セグメント状態を変えるため保守的に `writes_memory`。すべて `orders_ops=true`。
- Root: 上記 6 命令を SSA 適格にする。`memory.init` の data 索引・`data.drop` の
  索引範囲外は不正 Wasm として理由付き不適格。`memory.grow` は同一関数内でも
  `_w2m_mem_data` の再読込トリガに追加した（`region_mem_data_needs` が MemoryGrow を
  検出し、mutable 束縛 + grow 直後の `_w2m_mem_data = rt.mem.data` を出す）。
- Lower: Legacy と同じ runtime ヘルパ（`rt.mem.size/grow/copy/fill`、
  `rt.memory_init`、`rt.data_drop`）を構造化 AST で呼ぶ。`memory.size` は未使用なら
  落とし、`memory.grow` / bulk 系は副作用・trap 保持のため常に文を残す。
- 検証: 公式 core spec（`memory_copy,memory_fill,memory_grow,memory_size,data`、
  strict SSA、native）で 54/54 runnable modules、assert_return 4447/4447、
  assert_trap 31/31、OVERALL 4478/4478（skip は imports/linking 2 module と
  action-module 1）。e2e E64（7 cases: init/data.drop/fill/重なり copy/
  size/grow/境界/長さ 0/OOB trap/grow 後 v128 再読込/grow 失敗 -1）と
  wbtest A109。E63 の grow callee 3 cases は strict SSA の 2 関数統計へ更新。

### 12.26 Phase 7-ref/table（参照型・table 命令・imported linking）

- IR:
  - `ConstLit::NullRef(SType)`（参照型の null。Runtime は -1 sentinel）。mutable な参照型
    local のゼロ初期化にも使う。
  - `RefIsNull(v, out)` / `RefFunc(fidx, out)`。
  - `TableGet(tidx, ty, index, out)` / `TableSet(tidx, ty, index, val)` /
    `TableSize(tidx, out)` / `TableGrow(tidx, ty, init, delta, out)` /
    `TableFill(tidx, ty, dst, val, len)`（`ty` は funcref/externref）。
  - `TableCopy(dst_tidx, src_tidx, dst, src, len)` / `TableInit(eidx, tidx, dst, src, len)` /
    `ElemDrop(eidx)`。
- 効果: `ref.is_null`/`ref.func` は pure。table.get/set は `may_trap` + table 読み書き、
  table.size は読み取りのみ（DCE 可）、table.grow は読み書き（trap せず失敗 -1、DCE 不可）、
  table.fill/copy/init は `may_trap` + 書き込み、elem.drop はセグメント状態を変えるため
  保守的に `writes_table`。すべて `orders_ops=true`。
- Builder/Verifier/Lower:
  - `FuncRef`/`ExternRef` は Legacy と同じ `Int`（null=-1、funcref は関数索引）へ lower する。
    ref.null は -1、ref.func は function index、ref.is_null は `@rt.b2i(v < 0)`。
  - table.get/set は call_indirect と同じ符号なし明示 bounds check
    （`wasm trap: out of bounds table access`）の後に `rt.table_get` / `rt.table_set`。
    table.grow/fill/copy/init/elem_drop は runtime の `rt.table_*` / `rt.elem_drop` を呼ぶ
    （fill/copy/init の境界検査・abort は runtime 側）。
  - `ref.is_null`/`ref.func`/`table.size` は pure として未使用 DCE 可。table.get/set/grow/
    fill/copy/init/elem.drop は効果・trap を保持して常に文を残す。
- Root 適格性:
  - imported 関数（`call`）・imported global（`global.get/set`）・imported table（table 命令と
    `call_indirect`）を SSA 適格にする。imported global は従来どおり `rt.g_N`（初期値ゼロ）で、
    `register_all` は定義 global のみを初期化する。imported 関数は `rt.fn_sig_sig[slot]` に
    ホスト関数が登録される既存経路を使う。
  - 参照型の関数引数・戻り値・local、参照型 global、参照型シグネチャの call/call_indirect を
    適格にする（multi-value 結果は Phase 7-multi §12.27 で適格）。
  - table/ref の範囲・要素型検査: `plan.table_types`（imported + 定義の通し番号）で
    table 索引と funcref/externref を確認し、範囲外は `<mnemonic>@<idx>`、非参照 table は
    `table-type:<name>`、call_indirect は `call_indirect-table-type:<name>`。elem/data 索引の
    範囲外は `table.init@idx` / `elem.drop@idx` / `ref.func@idx` などで不適格。
- テスト: internal/ssa の ref 型許可に伴う builder/verifier 負例を型不一致・多値・stack 負例へ
  更新し、参照型の正例を追加。root wbtest は B10/B13/A47/A97/A100/A103 を新仕様へ更新し、
  未対応命令の代表を Phase 8 の `atomic.fence` へ差し替えた（Phase 8 で
  `atomic.fence` が SSA 適格になったため、現在は memory64 / multi-memory /
  memory-absent ゲートへ差し替え済み。§12.28）。e2e E65（8 cases:
  ref.null/ref.is_null、table get/set/size/grow/fill/copy+call_indirect、
  table.init/elem.drop、elem.drop 後 trap、table.get/set/fill OOB trap、table.grow 失敗 -1）。
  core spec（table_get/set/fill/init/copy/grow/size、ref_func/ref_is_null/ref_null、table）は
  strict SSA で 99 module blocks 中 27 skipped（imports/linking）、72/72 runnable modules が
  Transpile/Compile OK、assert_return 237/237。assert_trap は native `moon test` の
  `panic` テスト unsupported 問題（S8 調査）があるため件数を合格根拠にしない。

### 12.27 Phase 7-multi（多値結果の SSA 対応）

- IR: `Call` / `CallIndirect` の `result_types` / `results` は 2 個以上を許可する。
  Builder は結果型ごとに `ValueId` を作って左から順に stack に push し、Verifier は
  `results.length() == result_types.length()` と各結果の型・定義を検査する
  （`UnsupportedShape` の 0/1 制限を撤廃）。関数シグネチャの結果 >1 も
  `ssa_eligibility_reason` の `multi-value-result` ゲートを撤廃する。
- Lower:
  - 関数結果 >1 は `MType::Tuple`（`(Int, Int64)` 等）と `return (v_a, v_b)` へ lower する
    （`lower_func` は既存対応）。
  - `Call` / `CallIndirect` の多値結果はタプル分解 let
    `let (v_a, v_b) = (rt.fn_sig_<sig_id>[...])(...)` で束縛する。使われる結果だけを名前で
    受け、未使用結果は `_`（例: `let (_, v_1) = ...`）、全結果未使用なら `let _ = expr` で
    呼び出し・trap を残す。定義済み値の重複・未定義は LowerError。
  - `tools/common/codegen.mbt` の `parse_chunk_funcs` は戻り型が `(` で始まる場合に
    括弧の対応を数えて `(Int, Int64)` のような空白入りタプルを 1 つの `ret_type` として読む。
- Root: `ssa_call_reason` / `ssa_call_indirect_reason` / `ssa_eligibility_reason` から
  `multi-value-result` を削除。多値結果の callee を呼ぶ caller も strict SSA で生成する。
- テスト: internal/ssa の Builder/Verifier 多値負例を正例へ更新し、dump の多値テストを
  Verifier OK に変更。lower_wbtest に多値 call のタプル束縛・片方未使用・全結果未使用の
  golden、E66（direct call / call_indirect / partial drop）を追加。root は B11 / A100 /
  A103 の多値ケースを strict SSA 成功へ更新。`tools/common` の戻り型パーサにタプル戻り型
  テストを追加。core spec の多値結果を含む `call` / `func` / `block` / `br` / `if` / `loop` /
  `select` を strict SSA で再実行して確認する。

### 12.28 Phase 8（atomic 67 命令の strict SSA 対応）

- 対象: threads proposal の atomic 67 命令（0xFE）。内訳は atomic load 7・atomic store 7・
  atomic RMW/xchg 42（add/sub/and/or/xor/xchg × 7 形状）・atomic cmpxchg 7・
  `memory.atomic.wait32` / `wait64` 2・`memory.atomic.notify` 1・`atomic.fence` 1。
  SIMD 236 命令（`docs/simd/inventory.tsv`）とは別集計で棚卸しする
  （`docs/ssa/inventory.md` §13 / `docs/ssa/inventory.tsv` の atomic 行）。
- IR（`internal/ssa/types.mbt`）:
  - `AtomicShape`（`AtomicI32` / `AtomicI64` / `AtomicI32_8U` / `AtomicI32_16U` /
    `AtomicI64_8U` / `AtomicI64_16U` / `AtomicI64_32U`）。`width()` は 1/2/4/8、
    `result_type()` は i32/i64、`align_exp()` は自然アラインメント指数（log2 width）。
  - `AtomicRmwOp`（`RmwAdd` / `RmwSub` / `RmwAnd` / `RmwOr` / `RmwXor` / `RmwXchg`）、
    `AtomicWaitKind`（`Wait32` / `Wait64`）。
  - `OpKind` に 7 variant:
    `AtomicLoad(shape, memarg, addr, out)` / `AtomicStore(shape, memarg, addr, val)` /
    `AtomicRmw(op, shape, memarg, addr, val, out)` /
    `AtomicCmpxchg(shape, memarg, addr, expected, replacement, out)` /
    `AtomicWait(kind, memarg, addr, expected, timeout, out)` /
    `AtomicNotify(memarg, addr, count, out)` / `AtomicFence`。
    shape/op/kind の mnemonic・Runtime メソッド名・i64 sub-width の変換規則は
    `internal/ssa` のメソッドに一元化し、Legacy `emitter_func.mbt` と 1:1 にする。
- 効果（`docs/ssa/memory-effects.md` §11）:
  - 全 atomic は `sync=true`・`orders_ops=true`・DCE 不可。atomic load は
    `may_trap + reads_memory`、store は `may_trap + writes_memory`、RMW/cmpxchg は
    `may_trap + reads_memory + writes_memory`、wait/notify は
    `may_trap + reads_memory + host_reentry`、fence は `sync` のみ（trap/メモリ操作なし）。
- Builder/Verifier/dump:
  - Builder API: `atomic_load` / `atomic_store` / `atomic_rmw` / `atomic_cmpxchg` /
    `atomic_wait` / `atomic_notify` / `atomic_fence`。Wasm のスタック順（store は
    addr→val、cmpxchg は addr→expected→replacement、wait は addr→expected→timeout、
    notify は addr→count）で pop し、load/RMW/cmpxchg/wait/notify は結果を push、
    fence はスタック効果なし。
  - memarg align は atomic だけ **自然アラインメントへの一致** を要求する
    （`2^align = access width`。threads 仕様。非 atomic の `align <= natural` とは異なる）。
    Builder・Verifier・Lower・モジュール検証層の 4 層で検査する。
  - Verifier: address=i32、値/出力型は shape の結果型（sub-width も元の i32/i64）、
    wait の expected は wait32=i32 / wait64=i64・timeout=i64・out=i32、notify は
    addr/count/out=i32、fence は入出力なし。出力定義は load/rmw/cmpxchg/wait/notify の 1 個。
  - dump 形式（schema v1 の行追加）:
    - load: `vN = i32.atomic.load offset=0 align=2 addr=vM : i32`
    - store: `store i32.atomic.store value=vN addr=vM offset=0 align=2`
    - rmw: `vN = i32.atomic.rmw.add offset=0 align=2 addr=vM, vV : i32`
    - cmpxchg: `vN = i32.atomic.rmw.cmpxchg offset=0 align=2 addr=vM, expected=vE, replacement=vR : i32`
    - wait: `vN = memory.atomic.wait32 offset=0 align=2 addr=vM, expected=vE, timeout=vT : i32`
    - notify: `vN = memory.atomic.notify offset=0 align=2 addr=vM, count=vC : i32`
    - fence: `atomic.fence`
- 簡約パス（`internal/ssa_pass/engine.mbt`）: `op_output`（load/rmw/cmpxchg/wait/notify は
  単一出力、store/fence は出力なし）、`op_inputs`（addr / val / expected / replacement /
  timeout / count）、`op_is_removable = false`（全 7 variant）、`rebuild_kind`（入力値の
  置換のみ。shape/memarg/op は不変）。R01-R05 は atomic を書き換え・削除・並べ替えしない。
- Root（`ssa_build.mbt` / `ssa_validate.mbt`）:
  - `SsaLeaf` に `AtomicLoad` / `AtomicStore` / `AtomicRmw` / `AtomicCmpxchg` /
    `AtomicWait` / `AtomicNotify` / `AtomicFence` を追加し、`SsaLeaf::of` が `Instr` の
    67 variant を IR へ 1:1 で写す。統計は `ssa_op_counts` の wasm mnemonic ごとに
    個別集計され、SIMD mnemonic（`v128.*` / `i32x4.*` / `i8x16.*` 等）とは別名前空間。
  - 適格性: atomic 命令は memory 0（32-bit）を要求し、`multi-memory` / `memory64` /
    `memory-absent` の既存ゲートを共有する。`atomic.fence` はメモリを必要とせず、
    memory セクション無しでも適格。threads 仕様は atomic の検証条件に shared を
    要求しない（shared/unshared どちらも valid）。wait は unshared で実行時 trap する
    仕様だが、既存 Legacy runtime は単一スレッド近似で shared を検査しない（Q3/Q17）ため、
    SSA も同じ Runtime メソッドを呼んで Legacy と挙動を一致させる。
  - alignment: `ssa_validate_alignment` が DCE 前に全関数（不適格関数・到達不能コードを
    含む）を走査し、atomic の align が自然アラインメントに一致しない場合
    `invalid wasm: atomic alignment must equal natural alignment: <mnemonic>
    align=<shown> (natural <n>) (function #N)` で strict / 非 strict とも明示エラーにする
    （過大・過小とも不正 Wasm）。
- Lower（`internal/moon_backend`）:
  - validate/analyze/lower が全 7 variant を処理。全入力を無条件に needed にし、
    未使用結果でも `let _ =` で呼び出し・trap・順序を保持する（fence は式文）。
  - 生成形は Legacy `emitter_func.mbt` と 1:1: `rt.mem.atomic_load_*` /
    `atomic_store_*` / `atomic_rmw_*` / `atomic_rmw_cmpxchg_*` / `atomic_wait32/64` /
    `atomic_notify` / `atomic_fence`。addr は既存 load/store と同じく
    `@rt.mem_addr(addr, offset)` を常に経由する。i64 sub-width store は `.to_int()`、
    i64 の 8/16 ビット RMW/cmpxchg は入力を `.to_int()`・結果を `.to_int64()` にする
    （i64.rmw32/cmpxchg_u は Int64 入出力のため変換なし）。スカラー atomic のみの関数は
    `_w2m_mem_data` 束縛を出さない。
  - 実行時契約（既存 Legacy runtime の single-thread 意味論）: 自然アラインメント違反は
    `wasm trap: unaligned atomic`、OOB は `wasm trap: out of bounds memory access`。
    wait は整列検査後にメモリ値を比較し不一致 1 / 一致（timeout/未通知）2 を返し、
    ブロックしない。notify は整列検査のみで 0 を返す。fence は no-op。
    wait の unshared 実行時 trap は既存 runtime に未実装（§13 / Q3・Q17）。
- テスト:
  - `internal/ssa/atomic_wbtest.mbt`: 67 命令の mnemonic 集合・shape メタデータ・
    全 7 形状の load/store・42 RMW・7 cmpxchg・wait/notify/fence、効果フラグ、Builder の
    align 負例、Verifier の型/align/効果順序負例、dump 形式 golden。
  - `internal/ssa_pass/atomic_wbtest.mbt`: `op_output`/`op_inputs`/`op_is_removable`/
    `rebuild_kind`、未使用 atomic load の DCE 保持、全 family の非書換え・非削除・
    非並べ替え、R02 置換の入力伝播。
  - `internal/moon_backend/lower_wbtest.mbt`: 全 67 命令の生成 golden、offset の
    mem_addr 経由、未使用結果の `let _ =`、型/align 負例。
  - root `ssa_wbtest.mbt`: 全 67 命令が shared / unshared の両方で strict SSA 適格
    （fallback 0）、`ssa_op_counts` で atomic 67 件が個別集計され SIMD と混ざらないこと、
    `rt.mem.atomic_*` が 67 回生成されること、MEM_SHARED の反映、fence の memory 不要、
    memory-absent / multi-memory / memory64 ゲート、atomic alignment の strict / 非 strict
    明示エラー。`atomic.fence` を未対応代表にしていた A41 / A63 / A68 / A100 / A103 は
    memory64 / multi-memory / memory-absent ゲートへ差し替えた。
  - e2e（`tools/ssa_e2e`）: E67 系 7 cases。E67-atomic-load-store（shared memory、
    load/store 14）、E67-atomic-rmw（RMW/xchg 42）、E67-atomic-cmpxchg（cmpxchg 7、
    masking/truncate）、E67-atomic-wait-notify-fence、E67-atomic-trap-unaligned
    （`trap:unaligned_atomic`）、E67-atomic-trap-oob、E67-atomic-unshared（wait を除く）。
    Node engine オラクルは shared memory を扱え、unshared atomic も受理する。trap 語彙は
    Node の unaligned メッセージと runtime の `wasm trap: unaligned atomic` を
    `trap:unaligned_atomic` に正規化する。

### 12.29 Phase 9（DCE / CSE / 定数伝播 / 範囲解析の独立 ON/OFF と証明）

- **設定・API**: `internal/ssa_pass.PassConfig` に `enable_constprop` / `enable_cse` /
  `enable_dce` / `enable_range` を加算（既定は全 false）。`simplify(f, config) -> SimplifyResult`
  の `applied` は常に 9 要素固定順（`r01,r02,r03,r04,r05,constprop,cse,dce,range`、0 件を含む。
  Phase 10/11 で 15 要素へ拡張。§12.31 参照）。
  `rejected` は `String::compare`（shortlex）昇順。既存 `SsaOptions.simplify` / CLI
  `--ssa-simplify` は `r01..r05` に加えて `constprop,cse,dce,range` を受け付ける。
  `none` は空、`all` は当時 9 規則すべて（現行 15。§12.31）、未知規則は明示エラー、`--ssa=legacy` /
  `--no-opt` / `--no-recover` / `--recover` との既存制約は不変。CLI サマリの
  `ssa_simplify=[...]` は当時 9 パス（現行 15）の適用件数を固定順で表示する。統計は関数横断で加算し、
  適用 0 のキーは記録しない。
- **DCE（`dce.mbt`）**: 関数全体（block/loop/if 子領域・スコープ跨ぎ）の使用回数を数え、
  使用回数 0 の movable（`op_is_removable` = 純粋・非 trap・副作用なし）な定義を削除し、
  新たに未使用になった入力へ再帰伝播する。`Drop` は `op_effect(Drop)` が pure で、評価は
  入力の定義 op が担うため透過的に除去する（入力を削除できるのは movable な場合だけ）。
  残す: trap（div/rem・trunc・load/table.get 等、`dce:kept-trap`）、副作用・状態・制御
  （`dce:kept-effect` / `dce:kept-call` / `dce:kept-state` / `dce:kept-control`）、
  `local_inits` の合成 init Const（pos < 0、`dce:kept-local-init`）、領域引数・構造 op の
  出力・関数引数。Verifier は DCE の直前と直後に実行し、違反は `SimplifyError`。
  決定論は DFS の op 順。`applied` は削除 op 数、`rejected` は残した未使用定義の理由別件数。
  `func.local_inits` と `values` の対応は壊さない（削除値は values に未使用で残る）。
- **CSE（`cse.mbt`）**: **同一 Region 内**で、同じ整数演算・同じ即値・同じ SSA 値 ID の
  入力を持つ純粋・非 trap の演算（`Const`(i32/i64)、整数 `Bin`（div/rem を除く）、整数 `Un`
  （trunc を除く）、整数 `Cmp`、i32/i64 結果の `Select`）の後者を前者の既存値へ置換し、
  後の op を削除する。対象は `internal/ssa_pass/cse.mbt` の `cse_decision`。入力は置換解決後の
  ValueId で正規化する。`Op.pos` は再採番しない。**領域を跨ぐ統合はしない**（親子・then/else・
  ループ運搬値は各領域の独立 `seen`）。**可換な入力順の入れ替えは扱わない**（`add a,b` と
  `add b,a` は別式）。不適用: trap（`cse:trap-op`）、浮動小数点・NaN（`cse:float-nan`）、
  メモリ/global/table/call/bulk（`cse:effectful-op`）、local.tee 等の状態（`cse:state-op`）、
  v128/参照型（`cse:unsupported-op`）。合成 init Const（pos < 0）は候補にしない。
  CSE は重複 op を削除するだけで、未使用入力を削除しない（DCE の責務）。
- **定数伝播（`constprop.mbt` + `int_fold.mbt`）**: i32/i64 の純粋整数 `Bin` / `Un` / `Cmp` を、
  オペランドが定数（`Const`、または `LocalTee` 入力を辿って解決）なら `Const` へ差し替える。
  チェーンは 1 パス内で伝播する（`rewrites` 経由）。`Select` は cond が定数なら選ばれた枝の
  既存値へ置換し、cond 非定数でも両枝が同一 SSA 値ならその値へ置換、両枝が同じ定数値なら
  その `Const` にする。div/rem は trap しないと値レベルで確認できる場合だけ折り畳む
  （`div_s(MIN,-1)` / ゼロ除算は `constprop:trap-preserved` で元の op と trap を残す。
  `rem_s(MIN,-1)=0` は trap しないので折り畳む）。f32/f64（NaN payload・丸め・±0・snan）、
  trunc/reinterpret、v128/SIMD、参照型は折り畳まない（`constprop:unsupported-op`）。
  非定数オペランドは `constprop:operand-not-constant`、select の非定数 cond は
  `constprop:cond-not-constant`。折り畳みで未使用になった定義は削除しない（DCE の責務）。
  `Op.pos` と出力 ValueId は不変。
- **範囲解析（`range.mbt`）**: **解析のみ**の独立パス。単体では IR を変更しない（dump・生成コード
  不変、統計のみ）。`analyze_ranges(f) -> RangeAnalysis` が値ごとの `ValueFact`
  （`ty` / `constant : Int64?` / `umin` / `umax` / `smin` / `smax` / `known_zero` / `known_one`）
  を返し、`RangeAnalysis::get(v)`（無ければ None = ⊤）、`fact_or_top(f, v)`、
  `RangeAnalysis::dump(f)`（値 ID 順、不明は `?`）を公開する。i32/i64 の const / and / or /
  xor / shl / shr_s / shr_u / rotl / rotr / add / sub / mul / wrap / extend8_s/16_s/32_s /
  extend_i32_s/u / eqz / clz / ctz / popcnt / 整数 cmp / select を transfer し、それ以外の
  整数型出力（load/call/global/table/trunc/float cmp 等）と block/loop/if 結果は ⊤
  （理由 `range:unsupported-op` / `range:control-result`）。整数 transfer が不明に落ちた
  場合は `range:unbounded`。`applied` は ⊤ より精密な事実を得た値数（`Const` 単体と単なる
  `LocalTee` 別名は数えない）。未対応出力型（f32/f64/v128/ref）は対象外で拒否件数にも数えない。
  wrap・シフト量の下位 5/6bit・符号拡張・trap し得る結果は ⊤ を守る。ループ・合流は ⊤ から
  始める保守的近似。trap 削除・BCE は行わない（Phase 10 の独立パスと証明の責務）。
- **証明**: `internal/lemmas/p9` に 15 補題を追加（`moon prove` は div_guard 1 +
  lemmas 11 + lemmas/p5 15 + lemmas/p9 15 = **42 goals**。CI ratchet は 42）。
  `p9_*` は wrap なし add/sub/mul・shl/shr_u の範囲（量 4 のモデル）・low-bits 上界・
  signed-from-unsigned・extend8_s/16_s の範囲・extend_u の範囲・select の定数 cond・
  div/rem の trap 条件を値レベルで証明する。未証明は `README.mbt.md` に明記:
  既知ビットのビット演算 transfer、任意シフト量、データフロー全体の健全性（join/ループ）、
  trap 保存の全体、生成コードとの一致。
- **テスト**: `internal/ssa_pass/phase9_wbtest.mbt`（各パス独立 ON/OFF・適用/不適用・
  件数・trap/副作用保存・構造/スコープ・DCE 前後 Verifier・決定論・事実 API・dump）、
  root `ssa_wbtest.mbt` の Phase 9 節（constprop/cse/dce/range の dump・生成コード・統計の
  ON/OFF 差分、SsaOptions 検証、固定順・決定論）、`cmd/main` の規則名/サマリ wbtest、
  `tools/ssa_e2e` の S-CONSTPROP-* / S-CSE-* / S-DCE-* / S-RANGE-* 8 ケース（OFF/ON/engine
  3 者比較 + self-check）、workflow の CLI matrix と ratchet 42。既存 R01-R05 の期待値は
  9 キー化と `PassConfig::all()` の新パス分のみ最小更新。
- **Phase 10 への引き継ぎ**: BCE / アドレス簡約は `analyze_ranges` の `ValueFact` を入力にし、
  メモリ op の `addr` 値の `umax` / `known_zero` と offset から境界を導く。trap を消す判断は
  独立パス + 前提の健全性証明 + 反例テストを伴う。現時点の範囲解析は整数演算と
  mask/シフト/extend が中心で、load 結果・call 結果・ループ運搬値は ⊤、`If`/`Block` 結果も ⊤。
  既知ビットの一般的な transfer は `RangeAnalysis` 内部で実装済みだが機械証明は
  low-bits 上界のみ。Phase 8 atomic は統合済みで、`op_effect` / `op_is_removable` /
  `cse_decision` / `constprop` / `dce_keep_reason` / `range` の分類へ明示的に追加し、
  `phase9 integration: atomic ops are kept and classified by each pass` で
  trap・副作用を落とさず CSE/constprop/range の対象にしないことを固定する。

### 12.30 Phase 10（メモリ・ループ最適化: アドレス簡約 / BCE / ロード転送 / 冗長ストア除去 / LICM）

- **設定・API**: `internal/ssa_pass.PassConfig` に `enable_addr` / `enable_bce` /
  `enable_load_fwd` / `enable_store_elim` / `enable_licm` と、BCE・ストア除去の
  入力である `has_memory` / `mem_min_pages` を加算（既定は全 false / 0 =
  「メモリ下限不明」）。`simplify` の `applied` は常に 14 要素固定順
  （`r01,r02,r03,r04,r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce`、
  0 件を含む）。Phase 11 で `expr` を加えて 15 要素になった（§12.31）。`SsaOptions.simplify` / CLI `--ssa-simplify` は同じ 14 規則名を
  受け付け、`all` は当時 14 規則すべて（現行 15）、`none` は空、未知規則は明示エラー。
  CLI サマリの `ssa_simplify=[...]` も 14 パス（現行 15）の適用件数を固定順で表示する。
  `load-fwd` / `store-elim` は SSA IR を書き換える独立パス、`addr` / `bce` /
  `licm` は lower 時の解析・コード生成フラグで、`simplify` では同じ規則名で
  計画・適用件数を観測する（IR は解析のみで不変）。root は `ModulePlan` の
  `has_memory` / `mem_min` を `PassConfig` と lower オプションへ渡す。
  規則 OFF の dump・生成コード・`TranspileStats` の非ゼロ配列は従来と一致する
  （`applied` は 14 キー固定順で新規則が 0 件のまま、CLI サマリも 14 キー）。
- **アドレス簡約・BCE の計画（`memopt.mbt`）**: `plan_memory(f, MemPlanInfo)` が
  `analyze_ranges(f)` の `ValueFact` と初期メモリ下限から、op `pos` ごとの
  `MemOpPlan { elide_addr, unchecked }` を返す（IR 不変）。
  - **BCE**: `umax + offset_u32 + width <= min_pages * 65536` を証明できた
    load/store/load_lane/store_lane だけ `unchecked = true`。min_pages は
    1..32767（ランタイムの上限 32767 pages）を要求し、メモリは grow で
    拡大のみ（縮小しない）なので、初期 min は関数実行中の安全な下限。
    `umax` は符号なし上界なので、u32 オフセット加算の溢れ・`0x7FFFFFF0`
    超え・幅込み OOB のいずれも起こらない。OOB になり得るアクセス
    （事実 ⊤、巨大 offset、min_pages=0、32767 超）は check を消さず
    `bce:no-min-memory` / `bce:not-provable` を記録する。
  - **アドレス簡約**: offset=0 の checked アクセスは checked wrapper の
    境界検査（`addr_u32 > byte_len - width`、byte_len <= `0x7FFF0000`）が
    `@rt.mem_addr(addr, 0)` の `> 0x7FFFFFF0` trap を包含するため（語彙は同じ
    `wasm trap: out of bounds memory access`、SSA ではオペランドは評価済みの
    値）、`mem_addr` を省略して `addr` を直接渡す。mem 情報が不明・32767 超の
    場合は `umax <= 0x7FFFFFF0` を証明できたときだけ省略する。offset=0 の
    unchecked は BCE 証明（`sum < min_bytes <= 0x7FFF0000`）から省略できる。
    offset>0 は `offset >= 0`（u32 ビットで 2^31 未満）かつ
    `umax + offset <= 0x7FFFFFF0` を証明できたときだけ `addr + offset` へ
    即値化する（加算は wrap せず `mem_addr` は trap しない）。負の Int32
    オフセット・不明 addr は即値化せず `addr:unproven`。
  - **atomic は対象外**（`addr:atomic` / `bce:atomic`）。atomic runtime は
    整列検査を `mem_addr` より先に行うため、省略で trap 種別（unaligned vs
    OOB）が変わり得る。Phase 8 atomic の生成形・効果順序は不変。
  - lower は計画を `@moon_ast.MMemArg` の `addr_mode`（`AddrMemAddr` /
    `AddrDirect`）と `check_mode`（`AccessChecked` / `AccessUnchecked`）へ写す。
    Printer の生成形は次: スカラー checked `rt.mem.load_i32(addr)` /
    `rt.mem.store_i32(addr + off, val)`、unchecked `rt.mem.load_i32_unchecked(...)`
    / `rt.mem.store_*_unchecked(...)`、v128 は `check_v128`、SIMD
    拡張/splat/zero/lane は `check_bytes` を BCE 時だけ外して
    `@simd.<api>(_w2m_mem_data, addr, ...)` へ直接渡す。`MMemArg` の既定は
    従来の `AddrMemAddr` / `AccessChecked` で、OFF の生成コードは Phase 9 と
    完全一致。
- **ロード転送（`load_fwd.mbt`）**: 同一 Region の直線的実行順で、
  (1) 直前の Store が同じアドレス（同一 SSA 値、または範囲解析で同じ i32
  定数と分かる別 ValueId）・同じ offset で、フル幅の同一ビット表現
  （`i32.store`↔`i32.load`、`i64`、`f32`、`f64`、`v128` の 5 組）なら Load の
  結果を Store の値へ置換して Load を削除、
  (2) 直前の Load が同じアドレス・offset・同じ `LoadKind` なら後続 Load を
  前の Load 結果へ置換して削除する。
  間に `writes_memory`（store / grow / bulk / atomic 書き込み）、`calls` /
  `host_reentry`（直接・間接 call・import 呼び出し）、`sync`（atomic / fence）、
  `control`（block / loop / if / br_if）、trap し得る演算、`LoadLane`、
  `memory.size` などが入るとキャッシュを無効化する。透過は純粋演算・local
  状態・global get/set・非 trap 参照/SIMD のみ（`phase10_op_transparent`）。
  部分幅 store（store8/16/32）・幅違い・符号拡張の異なる load は転送しない
  （`load-fwd:kind-mismatch`）。trap 保存: store が成功して到達したなら同じ
  実効アドレス・幅の load は境界内、前の load が成功して到達したなら同じ load
  は trap しない（メモリは縮小しない）。転送で消えるのはこの冗長な trap だけ
  で、元の store / 前の load の trap は残る。`Op.pos`・ValueId・値型は不変。
- **冗長ストア除去（`store_elim.mbt`）**: 同一 Region で、Store A の後に
  透過演算だけを挟んで Store B が来て、B が A の全バイトを上書きする
  （同じアドレス・同じ offset、`width(B) >= width(A)`）なら A を削除する。
  A・B とも非 trap と証明できた場合だけ削除する（証明は BCE 条件、または
  同じ Region の先行 Load/LoadLane が同じアドレス・offset・幅 >= 対象幅の
  ガードアクセスになっていること）。上書き側 B が trap し得る場合は
  trap 時に A の書き込みが観測されるため pending も含めて保持する。
  間に Load/LoadLane の読み取り、trap、call / grow / bulk / atomic / table /
  制御、別名の可能性がある別 store、lazy な StoreLane が入った場合は削除しない。
  不適用理由は `store-elim:trap-preserved` / `observed` / `barrier` /
  `not-overwritten` / `lane-unsupported`。出力を持たない store の削除は
  `RuleCtx.removed`（pos 指定）で行い、`Op.pos`・ValueId・順序は不変。
- **LICM（`licm.mbt` + lower）**: `plan_licm(f, enable)` は各 `Loop` op の
  直下 ops から、`phase10_op_hoistable`（整数 Bin/Un/Cmp、Select、整数 SIMD、
  RefIsNull/RefFunc）で全入力が Loop op より前に定義済み（または同じループで
  先に hoist した op の出力）のものを選ぶ。`child.param_values`・ループ内定義・
  ループ結果・local.get / global.get / memory.size / load 依存は不変とみなさない。
  除外は trap（`licm:trap`）、メモリ読み書き（`licm:memory`）、call
  （`licm:call`）、atomic（`licm:atomic`）、global（`licm:global`）、状態
  （`licm:state`）、table（`licm:table`）、float/NaN（`licm:float-nan`）、
  非不変（`licm:not-invariant`）。構造 op・br_if は候補外、ネストした
  Block/If 内の演算は hoist しない。
  **IR は変更しない**（`Op.pos`・ValueId スコープ・Verifier を壊さないため）。
  lower は `Loop` op の直前（同じ制御位置）で hoist 対象 op を 1 回だけ let
  として出し、ループ本体からは `hoist_skip` で省く。これによりゼロ回・即
  脱出のループでも hoist 文は Loop に到達しない実行では走らず、到達して本体
  が即分岐する場合も対象は非 trap・副作用なし（NaN 自由度も除外）なので
  余分な評価は観測不能。trap を早める移動・call/grow/atomic/別名 store で値が
  変わり得る移動は行わない。
- **証明と未証明範囲**: `internal/lemmas/p10` に 6 補題を追加し、`moon prove`
  は div_guard 1 + lemmas 11 + lemmas/p5 15 + lemmas/p9 15 + lemmas/p10 6 =
  **48 goals**（CI ratchet は 42→48 へ引き上げ）。p10 補題は offset=0 の
  checked wrapper 境界検査による `mem_addr` trap 包含（`byte_len <= 0x7FFF0000`）、
  offset 即値化の wrap なし、BCE 条件 `umax + offset + width <= pages*65536`
  からの非 trap、ページ上限 32767 の `mem_addr` 上限、非縮小メモリでの
  load 継続安全、上書き store の trap 保存を値レベルで証明する。
  未証明の範囲: (a) `analyze_ranges` のデータフロー健全性と `ValueFact` の
  上界性（特にループ・join は ⊤）、(b) 実メモリ・実加算・実装コードとの
  対応とホスト再入・単一スレッド前提、(c) 同一 SSA 値/同一定数を超える
  別名解析とバイト単位のメモリ内容、(d) LICM の入力支配・純粋性・trap 非発生
  のプログラム全体への持ち上げ、(e) 生成コードとモデルの一致。
  これらは反例テスト（OOB / 符号なし wrap / min_pages=0 / 別名 / 部分幅 /
  call / grow / atomic / ゼロ回・即脱出ループ）と差分 e2e で固定している。
- **P10-5 / P10-6 の判断**: P10-5 直接 call 化（同一 chunk・非 override 定義
  関数を `(rt.fn_sig_*[...])(rt, ...)` から直接呼び出しへ）は、call オーバー
  ヘッド計測（S7 K1-K4）と override/import/再帰/多値の契約変更を伴うため
  Phase 10 では実装せず、Phase 11/12 の残件として記録する。P10-6
  `loop_store` 再評価（Legacy `sink_loop_stores` 相当、Q15）も SSA の
  ループ状態写像・store 順序契約への影響が大きく、Phase 10 の安全側
  最適化からは切り離して Phase 12 以降の検討項目として残す。
  **Phase 12 で両方実装した（§12.32）。** P10-5 は SSA lower の既定（同一 chunk・非 override
  定義関数）、P10-6 は `store-elim` 規則の lower 側適用（`enable_store_sink`）として実装し、
  Phase 10 の IR パス・14 キー・既定 OFF の契約は変えていない。
- **テスト**: `internal/ssa_pass/phase10_wbtest.mbt`（config / 14 キー /
  load-fwd・store-elim・licm の適用・不適用・反例・定数アドレス等価・
  Verifier・決定性）、`internal/moon_backend/phase10_wbtest.mbt`（addr /
  bce / check_v128 / check_bytes / atomic 非適用 / LICM の生成コード golden と
  ON/OFF 差分）、root `ssa_wbtest.mbt` の Phase 10 節（dump・生成コード・統計・
  決定論・SsaOptions 検証）、`cmd/main/phase10_wbtest.mbt`（CLI 規則名・
  サマリ）、`tools/ssa_e2e` の S-ADDR-* / S-BCE-* / S-LOAD-FWD-* /
  S-STORE-ELIM-* / S-LICM-*（fixture S10）と self-check、`moon_ast` printer の
  MMemArg モード。既存の 9 キー固定テストは 14 キー化のみ最小更新（理由コメント
  は Phase 9 節と本節）。既存テストの削除・skip・ratchet 緩和はなし。

### 12.31 Phase 11（式復元: 使用回数・コスト・深さ・Region・支配による lower 時展開）

- **設定・API**: `internal/ssa_pass.PassConfig` に `enable_expr` を加算（既定 false）。
  `simplify` の `applied` は常に 15 要素固定順
  （`r01,r02,r03,r04,r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr`、
  0 件を含む）。`expr` は最後に評価される。`SsaOptions.simplify` / CLI `--ssa-simplify` は
  `expr` を受け付け、`all` は 15 規則すべて、`none` は空、未知規則は明示エラー。
  CLI サマリの `ssa_simplify=[...]` は 15 パスを固定順で表示する。
  `internal/moon_backend.LowerMemOpts` に `enable_expr`、`LowerStats` に `expr_applied` を加算。
  `expr` は `addr` / `bce` / `licm` と同じ lower 時のコード生成計画で、SSA IR・dump・Verifier は
  不変（`simplify` は計画・適用/不適用件数のみを記録する）。OFF の dump・生成コード・統計は
  完全一致。root は `simplify` の結果を統計へ、`enable_expr` を lower オプションへ渡す。
- **式復元モデル（`internal/ssa_pass/expr_plan.mbt`）**:
  - **使用回数**: 関数全体（body / block / loop / if 子 Region・分岐引数・終端・構造 op の
    入口引数を含む）を DFS で数える。lower が同じ operand を複数回実体化する箇所は重みを付ける:
    `br_table` の引数はターゲット数、index は `targets.length() - 1`、
    `LocalTee` の値・`TableGet` / `TableSet` の index・`CallIndirect` の index は 2。
    lower が式を出さない `Drop` と、状態値の別名である `LocalGet` は参照に数えない。
    block / loop の入口引数は子 Region、if の入口引数は then と else の両 Region の使用として
    数える（生成コードで複製されるため）。
  - **定義・使用 Region と支配**: 各値の定義 Region と op 順を記録し、使用 Region が定義 Region と
    異なれば `expr:cross-region`（親 Region の値を子 Region へ持ち込むと Block/If で複製・
    Loop で再評価が起きるため拒否）。同一 Region でも使用順が定義順以前なら
    `expr:not-dominating`。オペランドが未定義・後方定義・循環の場合も `expr:not-dominating`。
  - **対象**: 純粋・非 trap・副作用なし・状態/メモリ/global/table 読み取りなし・NaN 自由度なしの
    単一出力 op。具体的には pos >= 0 の `Const`、整数 `Bin` / `Un` / `Cmp`、`Select`、
    整数 SIMD（`Bin` の整数 SIMD 演算、`Un` の整数 SIMD 演算、ExtractLane / ReplaceLane /
    Splat / Bitmask / AllTrue / AnyTrue / V128Bitselect / I8x16Shuffle / V128Shift / V128Cmp /
    V128Narrow / V128Extend / V128ExtMul / V128ExtAddPairwise / V128Dot）、`RefIsNull` /
    `RefFunc`。`ExtractLane` 等の整数 lane 出力は `engine.mbt` の `op_output` が扱わないため、
    `expr_plan.mbt` の `expr_single_output` で補う（他パスの既存挙動は変えない）。
    浮動小数点・float SIMD・trunc・div/rem・load/store / memory.* / atomic / table / global /
    local.* / call / call_indirect / 構造 op は対象外で、不適用理由を `expr:trap` /
    `expr:float-nan` / `expr:memory` / `expr:atomic` / `expr:table` / `expr:global` /
    `expr:state` / `expr:call` に記録する（構造 op / `BrIf` / `Drop` は候補収集の対象外で
    件数に数えない。`expr:unsupported` / `expr:control` は防御的分類で現行経路では到達しない）。
    多値 call は 1 op につき `expr:call` 1 件（結果ごとに数えない）。multi-result の
    構造 op 出力は候補にしない。合成ゼロ初期化 Const（pos < 0）も候補にしない。
  - **インライン化条件**: 使用回数が 1（重み込み）、同一 Region、支配、式コスト <= 12、
    深さ <= 4、関数全体のインライン化ノード合計 <= 128 のすべてを満たす。
    式コストは `1 + 各オペランドの参照コスト`（オペランドがインライン化されるならその式コスト、
    そうでなければ変数参照 1）。比較 / `@rt.b2i` ラッパ / `RefIsNull` / `all_true` /
    `any_true` / `eqz` は +1、`Select` は条件比較込みで +2。深さはリテラル・変数参照を 1 とし、
    演算ごとに `1 + ラッパ段数 + max(オペランド深さ)`。
    単一使用のインライン化は let 束縛と参照（約 2〜3 ノード）を消すだけで AST を増やさないため、
    ノード上限・深さ上限・合計予算は AST の過大化と lower の複雑化を防ぐ安全弁として使う。
    複数使用はコストに関係なくインライン化しない（重複評価・生成コード肥大を起こさない）。
    不適用理由は `expr:multi-use` / `expr:cross-region` / `expr:not-dominating` /
    `expr:cost` / `expr:depth` / `expr:budget` / `expr:licm-hoisted` と上記の効果分類。
    使用回数 0 の純粋値は lower の DCE が落とすため候補に含めない。
  - **LICM 相互作用**: `licm` も有効な場合、LICM が hoist する op は `expr:licm-hoisted` として
    展開しない（hoist の効果を打ち消さない）。`licm` 無効なら同じ op は使用箇所で展開される。
  - **240 文字制限**: 式復元の判断に文字列長は使わない（上記の構造モデルのみ）。
- **lower の展開（`lower.mbt` / `lower_codegen.mbt`）**: `plan_expr(f, enable, hoisted_positions)`
  の `inlines[v]` が true かつ `needed[v]` の値を、`define_value` が `let` を出さずに式 AST として
  `inline_expr[v]` に保持し、`use_expr` が `Var(v)` の代わりにその式を返す。オペランドも
  インライン化済みなら入れ子の式になる。`defined` は立てるため未定義参照・二重定義検査は
  従来どおり。式はすべて純粋・非 trap で状態 / メモリ / global / table を読まないため、定義位置
  から使用位置への移動は副作用・trap・NaN の順序を変えない。Region を跨ぐ移動、ループ外への
  hoist、複数使用の複製はしない。対象外 op の結果（load / call / div / trunc / atomic /
  多値 call 等）は従来どおり `let` / `let (a, b)` / `let _` のまま残る。
  評価順は「Wasm の左から右」を SSA の op 順で保存し、`BrIf` の分岐引数や `Select` の
  選択枝へ純粋式を移しても観測可能な効果はない。値結果 slot の並列コピー（状態 slot は即時更新で独立）・LICM hoist・
  addr / bce のメモリ生成とは独立に働く（LICM hoist 対象のみ上記のとおり除外）。
- **240 文字制限と Legacy**: SSA 経路には 240 文字判定を残さない（上記）。Legacy の
  `push_val_recover` / `push_val_bool` / `recover_not` の `expr.length() <= 240` は
  **Phase 14 で Legacy 撤去とともに削除する**方針とし、Phase 11 では挙動・golden を変えないため
  残置する。Legacy は式を文字列として保持するため、AST ノード数・深さへの置換には文字列の
  再解釈が必要になり、`legacy-paths.md` A-35 の「生成文字列の字句走査」を増やすことになる。
  残存理由と撤去予定は `docs/ssa/legacy-paths.md` の A-15 / A-36 / A-39 と §7 に明記する。
- **統計の意味**: `expr` の `applied` は計画した候補数（addr / bce / licm と同じ規約）。
  lower が実際に `let` を省くのは `needed` な値のみで、dead な純粋連鎖では `expr` が
  計画件数を報告しても OFF/ON の生成コードが同一になり得る。既存の lower DCE が dead 値を落とす。
- **証明と未証明範囲**: 新しい `moon prove` 補題は追加していない（CI ratchet は Phase 10 の
  **48 goals のまま**、p10 の 6 補題分）。未証明: 使用回数・Region・支配の
  データフロー健全性、純粋性分類と lower の対応、コスト / 深さ / 予算上限が生成コード肥大を
  防ぐこと、評価順序・trap 順序の保存一般、Legacy 240 の挙動、生成コードとモデルの一致。
  これらは whitebox テストと e2e S11 の反例・差分で固定する。
- **テスト**: `internal/ssa_pass/phase11_wbtest.mbt`（config / 15 キー / 使用回数・Region・支配・
  cost/depth/budget・効果分類・多値 call・SIMD・LICM 相互作用・決定性）、
  `internal/moon_backend/phase11_wbtest.mbt`（ON/OFF golden・単一使用展開・複数使用の非複製・
  effect/trap 非展開・store/load 順序・cost/depth の生成形・240 文字超 v128 式の展開・Select・
  block/loop/if 跨ぎ・ループ内展開と LICM 優先）、root `ssa_wbtest.mbt` の Phase 11 節
  （dump/生成コード/統計の ON/OFF 差分・SsaOptions 検証・決定性）、`cmd/main/phase11_wbtest.mbt`
  （CLI 規則名・サマリ）、`tools/ssa_e2e` の S11 9 ケース（S-EXPR-pos / mem / i64-store8 /
  load-multi / trap-order / multi-call / call-once / simd / atomic、OFF/ON/engine 3 者比較 + self-check）。
  既存の 9 / 14 キー期待値は 15 キー化と `expr` の計画件数（IR 不変の計画が 1 件増える箇所）のみ
  最小更新し、理由コメントを付ける。既存テストの削除・skip・ratchet 緩和はなし。

### 12.32 Phase 12（P10-5 直接 call・P10-6 ループ store 末尾化・printer 優先順位）

- **P10-5 直接 call**: `internal/moon_backend.LowerMemOpts` に
  `direct_callees : Map[Int32, Bool]`（既定空）を追加し、空なら従来の
  `(rt.fn_sig_<sig_id>[<slot>])(rt, args...)`、対象なら
  `f_<func_idx>(rt, args...)` へ lower する（`lower_direct_call_expr`）。
  `ssa_build.mbt` の `emit_ssa_function` が `ModulePlan.funcs` から
  `fp.chunk_id == 現 chunk && fp.override_field is None` の関数だけを対象にする。
  cross-chunk / imported / override 対象は `rt.fn_sig_*` 経路のまま。
  `LowerStats.direct_calls` / `indirect_calls` と
  `SsaBuildStats.direct_intra_chunk_calls` / `indirect_cross_chunk_calls` を追加し、
  CLI サマリの `direct_calls` / `indirect_calls` は SSA 経路の件数も合算する。
  生成形は Legacy の直接 call と同じ `f_N(rt, ...)` で、`rt` は第 1 引数。
- **P10-6 ループ store 末尾化**: `internal/ssa_pass/loop_store.mbt` に
  `LoopStoreSinkPlan` / `plan_loop_store_sink(f, enable, has_memory, mem_min_pages,
  mem_shared)` を追加。IR は書き換えず、lower が対象 store をループ本体から省き
  （`sink_skip`）、ループ終了後の出口で 1 回だけ `MemStore` を出す。
  対象条件は (1) `Store` がループ領域直下に 1 個だけで、ループ内に他のメモリ op /
  ネスト制御 / call / atomic 等が無い、(2) ループが `br_if`/`br` で自己ラベルへ戻る
  通常のカウントダウン形で、他への脱出・`BrTable`・`Return` が無い、
  (3) store 値がループの結果（`outs[k]`、状態結果を含む）として運搬されている、
  (4) アドレスがループ外で定義された値か再実体化可能な定数、
  (5) アドレス範囲が BCE で trap しないと証明できる、(6) shared メモリでない、
  のすべて。store はループ内の全制御が終わった後に置くため、trap 順序・他メモリ op との
  順序・ループ実行回数 0 の場合の非実行を保つ。`LowerMemOpts.enable_store_sink` /
  `mem_shared`、`LowerStats.store_sink_applied` を追加し、`store-elim` 規則が
  ON のときだけ有効化する（IR の store-elim パスと同じ独立 ON/OFF）。適用件数は
  `ssa_simplify_applied["store-elim"]` に加算する。
- **printer 優先順位**: `internal/moon_ast` の `bin_prec` を MoonBit の実際の結合に
  合わせ、算術 > シフト > 比較 (`PREC_CMP = 4`) > `&` (3) > `^` (2) > `|` (1)、
  原子式 `PREC_ATOM = 8` とした。旧表はビット演算を比較より強く扱っていたため、
  Phase 11 `expr` が `if v_2 & 1 != 0` を括弧なしで描画し、生成コードが型エラーに
  なっていた（`if (v_2 & 1) != 0` が正しい）。比較のオペランドのビット演算には
  括弧が付き、ビット演算のオペランドの比較には括弧が付かない（MoonBit の結合と一致）。
- **検証**: `internal/ssa_pass/phase12_wbtest.mbt` の `loop_store` 単体（ON/OFF・
  shared/no-memory・trap 保存・複数 store・load 混在・store 前分岐・ネスト制御・
  早期 exit 分岐・値不一致・非不変アドレス・no-backedge）、root `ssa_wbtest.mbt` の
  Phase 12 節（P10-5 cross-chunk と override 対象が `fn_sig` に残ること、P10-6 の
  store がループ後 1 回・OOB/shared ではループ内に残ること、A98-A100/A108 golden の
  直接 call 更新、zero-trip は sink が Loop 直後の同じ外側制御位置に置かれることで非実行を保つ）、
  `tools/ssa_e2e` の E61/E63 期待値・self-check 更新（直接 `f_N(rt, ...)` 形、
  callee index/回数、void 式文、`let _ =`、引数順の改ざん検出を維持）、
  `moon check --deny-warn`、`moon test --target wasm` 1,271 tests、`moon prove` 48 goals、
  e2e 306 cases / 2,868 cells / self-check 1,326 を確認。性能結果は
  `docs/ssa/perf.md` §9 と `docs/simd/s8.md` §7 に記録する。

### 12.33 Phase 13（strict SSA 既定化）

- **前提の記録**: S6（SIMD 互換性）・S7（実測高速化）は合格。S8 は
  `docs/simd/s8.md` §7 のとおり**未達**（K1〜K4 全 4 ターゲットで元 Wasm 比 1.05 超、
  native core4 branch 1.726、bulk の変換時間・サイズ・ビルド時間退行）。本来のゲートは
  S6/S7/S8 の 3 判定すべて合格だが、ユーザー判断「未達でも良い」（2026-12-16）により、
  S8 未達を記録したまま Phase 13 を実施する。S8 を合格扱いにはしない。
- **既定の変更**:
  - `SsaOptions::default()` を `{ mode: SsaOn, strict: true, simplify: 全 15 規則 }` に変更。
    `transpile(m, cfg)` は `SsaOptions::default()` を使うため、公開 API の既定も
    strict SSA + 全 15 規則になる。
  - CLI の既定を `--ssa=on`（strict=true）・`--ssa-simplify=all` に変更。`--ssa-strict` は
    互換のため受理（既定で有効）。`--ssa=legacy` を明示した場合だけ旧来の
    Legacy 既定（非 strict・簡約 OFF・Legacy の exit 0 互換）へ戻す。
    `--ssa-simplify=none` は SSA 経路のまま全パス OFF。
    `--no-opt` / `--no-recover` / `--recover` は Legacy 専用のままで、既定・SSA 経路との
    併用は非ゼロ終了（`--ssa=legacy` を明示して使用）。
  - 不適格関数・Verifier 失敗・lower 失敗は既定（strict SSA）でフォールバックせず
    `TranspileError` / CLI 非ゼロ終了。不明オプションも既定では非ゼロ終了。
- **互換と Phase 14 への引き継ぎ**: Legacy 経路・`--ssa=legacy`・明示 Legacy を渡す
  `transpile_with_ssa` はまだ残る（ツールの Legacy 比較テストも明示 Legacy に切替）。
  `TranspileConfig.enable_opt=false` / `enable_recover=false` は Legacy emitter 専用で、
  SSA 経路では黙って無視せず明示エラーにする（`enable_dce` は共有の到達関数 DCE で有効）。
  `tools/spec_runner` の `--ssa off` 既定（Legacy）と `--ssa on` の非 strict 写像
  （`strict=false`・`simplify=[]`）は S6/CI ratchet と既存挙動を守るため Phase 14 まで残す。
  Phase 14 の独立 PR で Legacy 経路・`Inline(String)`・暗黙 fallback・切り替え・
  死んだ補助処理を撤去し、旧経路依存テストを元 Wasm / 独立期待値へ置換する。
- **検証**: `ssa_wbtest.mbt` の既定オプション検証（mode/strict/15 規則、`transpile` と
  `transpile_with_ssa(default)` の一致、strict 不適格のエラー、明示 Legacy の継続）、
  CLI の default / `--ssa=legacy` / simplify / no-opt / unknown-option マトリクス、
  `moon test --target all`、`tools/ssa_e2e` 306 cases / 2,868 cells / self-check 1,326、
  `moon prove` 48 goals。S8 未達の数値と理由は
  `docs/ssa/perf.md` §9・`docs/simd/s8.md` §7 を維持する。

### 12.34 Phase 14（旧経路撤去）

- **前提**: Phase 13 の main マージ（PR #68）後に別 PR で実施。S8 は引き続き未達の記録
  （`docs/simd/s8.md` §7）であり、合格扱いにはしない。
- **撤去**:
  - 旧文字列出力経路: `emitter_func.mbt`、`eval_ir.mbt`、`recover_expr.mbt`、`loop_store.mbt`、
    `dce.mbt`、`opt_range.mbt` と対応テスト（`eval_ir_wbtest.mbt`、`loop_store_wbtest.mbt`）。
    `Inline(String)` / `EvalStmt` / `Raw(String)` / 生成文字列の字句再解釈・240 文字判定は 0 件。
  - 共有部分の移設: `build_module_plan` / `ModulePlan` / 到達関数 DCE / `collect_modified_locals`
    を新規 `module_plan.mbt` に分離し、`emitter_pkg.mbt` の外枠生成（runtime/boot/chunk/meta）は維持。
  - API/CLI 切替: `SsaMode`、`SsaOptions.mode` / `strict`、`TranspileConfig.enable_opt` /
    `enable_recover`、CLI `--ssa` / `--ssa-strict` / `--no-opt` / `--no-recover` / `--recover`、
    `TranspileStats.opt_*` / `ssa_fallback_*` を撤去（ユーザー承認済みの破壊的変更）。
  - ツール同期: `tools/spec_runner` は strict SSA（簡約 OFF）固定、`tools/eval_order_regression` は
    SSA 単一モード、`tools/roundtrip` は `--modes` を撤去して SSA 固定、`tools/ssa_e2e` は
    fallback ケース・期待値フィールドを撤去。旧経路依存テストは削除し、意味検証は
    `ssa_wbtest` / `tools/ssa_e2e`（305 cases、元 Wasm オラクル）/ `tools/roundtrip`
    （1,380 cells、engine オラクル）/ spec_runner に置換・委譲した。
  - 仕様適合パリティ（strict SSA 既定化で顕在化した差分の解消）:
    (1) scalar `trunc_sat` 8 命令（i32/i64 × f32/f64 × s/u）を SSA UnOp / Moon AST /
    lower / dump / CSE に追加し、既存の `i32/i64_trunc_sat_f64_*` runtime ヘルパへ lower
    （f32 は `to_double()` 経由）。(2) 参照型（funcref/externref）の block 結果を
    `ssa_region_type_ok` で許可（lower は null を `-1` sentinel の `Int` で運搬）。
    funcref/externref の両方をテスト。
    (3) `emit_br_table` を入れ子 if/else から平坦な `if (idx != k) {} else { branch }`
    列＋default に変更（1000 分岐 `br_table` test の O(n^2) インデント 1GB 化を解消）。
    (4) `lower_analysis` の領域完了性判定を `(label.index*2 + tag)` キーでメモ化し
    （`region_completes_cached` / `op_falls_through_cached`）、自己ラベル脱出走査
    （`region_targets_label_cached`）も完了性キャッシュを共有（`block.wast` の深い
    入れ子で指数時間になっていたのを解消）。
    テストを追加（A52/A63/A65/A68/A95/A97/A100/A103/A104 復元、trunc_sat 8 命令、
    ref block + 256 分岐 br_table、30 段 nested if）。
- **検証**: `moon check --deny-warn`、`moon test --target all`（wasm/wasm-gc/js 1,219、
  native 1,264）、`moon prove` 48 goals、`tools/ssa_e2e --self-check`
  （cases=305 / cells=2861 / self_check 1323）、`tools/roundtrip` smoke 1,380/1,380、
  `tools/eval_order_regression` 48/48、core spec ratchet（js 7,449/7,449、
  native assert_return 6,843/6,843・assert_trap 0/606 は baseline どおり未実行、
  TARGET DIFF 0・baseline regression 0）、CLI exit-code matrix、および
  `docs/ssa/audit/legacy_paths_audit.sh`（旧ファイル・旧シンボル・旧切替 0 件）を確認。
  静的監査スクリプトは Phase 14 以降の再導入防止 CI として実行する。
- **残件**: S8 未達（K1〜K4 の SIMD 性能、native core4 branch、bulk の変換/ビルド）は
  本 Phase の対象外で未解消。旧経路を参照する履歴文書（`docs/ssa/legacy-paths.md` の旧定量節、
  `docs/simd/s6.md` の旧手順等）は履歴として残るが、現行手順は最新節を参照する。

## 13. 未決事項

Phase 0 で挙がった未決事項は §15 で決定した。残る実装詳細（複数値結果の lower 命名、`CallIndirect` の型情報の持ち方、式復元のコストモデル等）は該当 Phase の設計時に決定し、本契約を変更する場合は独立レビューを受ける。

## 14. 本契約の実装可能性検証（Phase 0 時点）

契約の主要仮定をリポジトリ外の隔離プロトタイプで検証済み（ローカル記録であり、本 PR の読者は再現できない。Phase 1 で作り直す）。検証した内容:

1. `internal/ssa`（`SType`/`ValueId`/`Region`/`Terminator`/`Op`/Builder/Verifier/dump）と `internal/moon_ast`（`MType`/`MLit`/`MExpr`/`MStmt`/`MFunc`/Pretty Printer）、
   `internal/moon_backend`（lower）を別パッケージとして構成し、Root から `@ssa`/`@moon_ast`/`@moon_backend` として import できること。`pub(all)` 型のクロスパッケージ利用が成立。
2. 手書き Builder で `(i32, i32) -> i32` の `add`+`mul` を構築 → Verifier 0 エラー → lower → Pretty Printer が
   `pub fn add(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int { ... }` を決定論的に出力すること（golden 3/3 成功）。
3. 未定義値使用の手組み IR を Verifier が拒否すること（負例）。
4. 生成コードで必要な MoonBit 構文の存在確認: ラベル付きブロックの値返し `let x = l~: { break l~ (5) }`、ラベル付き `while` + `continue`、多値戻りのタプル分解 `let (a, b) = f()`（将来の多値領域用）。
5. 未検証（Phase 1 実装で確認）: 生成パッケージの実ビルド・実行（e2e）、複数値結果の lower、状態運搬（可変 local）、分岐・ループの lower、`moon check --deny-warn` 下での警告ゼロ。

このプロトタイプはコードの正とせず、Phase 1 で `internal/` 配下の実装として作り直し、テストとともに PR する。

## 15. Phase 0 Root 判断（未決事項の決定）

`docs/ssa/fixtures.md` §9 の 10 項目に対する決定。fixture の Phase 区分はこの決定に従う。

| # | 決定 | 影響 |
|---|---|---|
| 1 | **構造型は Phase 1 に含める**。`OpKind` の `Block`/`Loop`/`If`/`BrIf`/`BrTable` と `Terminator` の全 variant、および Verifier の分岐・スコープ・arity 検査を Phase 1 で実装する。Builder の構築 API と lower は Phase 2/3。 | fixture B03、C05/C07〜C10/C15/C16/C18 が Phase 1 へ |
| 2 | **Phase 1 は可変 local を含む関数をフォールバック**（理由統計つき）。状態スレッディングと lower は Phase 2 で実装する。 | B09 は Phase 1 ではフォールバック期待 |
| 3 | **strict / TranspileError 時は CLI を非ゼロ終了**にする（`cmd/main`）。現行の「error を印字して exit 0」は新モードでは許さない。 | B07 CLI 変種、E10 |
| 4 | **`ssa_eligibility_reason` は到達不能コードを走査しない**（領域内で無条件終端が確定した後の命令をスキップ）。Phase 1 ホワイトリストに `unreachable` を含める。到達不能 `block`（A09）は `return` 後の走査打ち切りにより **Phase 1 適格**（IR に block は現れない）。 | A08/A09 |
| 5 | **統計キー**: `ssa_fallback_reasons` は `"<mnemonic>@<instr_index>"`（深さ優先の通し位置）を MoonBit `String::compare`（shortlex）昇順でソートした `Array[(String, Int32)]`。`ssa_op_counts` は wasm mnemonic（例 `i32.add`）。Map の反復順に依存しない。 | B06/B08 |
| 6 | **dump スキーマ v1 を Phase 1 で凍結**。`--dump-ssa` は SSI で生成した関数のみを wasm 関数索引昇順で出力する（フォールバック関数は含めず、統計で件数を出す）。行の意味変更は v2（独立 PR）。 | D06/D07 |
| 7 | **e2e は Phase 1 では `tools/ssa_e2e` の局所実装**とし、`tools/roundtrip` を変更しない。Node engine オラクルの JSON 契約（status/value/trap 分類）は `ssa_e2e` 内に実装し、契約テストで固定する。`tools/diff_oracle` への共有化は Phase 2 以降の独立 PR（roundtrip smoke 4140/4140 再実測を合格条件に含める）。 | E01〜E10 |
| 8 | `OK:void`（0 戻り）は `ssa_e2e` 内で扱う。roundtrip の共有 runner は Phase 1 では変更しない。 | E 系 |
| 9 | `--dump-ssa` はフォールバック混合時も SSI 生成関数のみ出す。フォールバック側の関数は dump しない。 | D06/D07 |
| 10 | **状態は関数終了で破棄**し、`Return` は Wasm results のみを運ぶ。状態 arity の検査は領域入口/出口（`Yield`/`Br`）側で行う（規約 (a)）。 | C12/C13 の期待値 |
| 11 | **分岐ラベル**: ターゲットは現在の領域自身か外側のみ（子孫不可）。関数ラベルへの条件付き分岐は `BranchTarget::Function`。自己ラベル Br は Block/If = 脱出、Loop = continue。 | P1-01 修正 |
| 12 | **ネスト return**: `Return` は任意の領域の終端として許可。終端別検査に変更し、Return した領域は results を親へ渡さない。 | P1-02 修正 |
| 13 | **関数本体の状態**: body は `params=[]`・`results=Func.results`（状態なし）、fallthrough = `Yield(Func.results)`。状態運搬は block/loop/if のみ。 | P1-03 修正 |
| 14 | **領域引数 ID**: `Region.param_values : Array[ValueId>` を追加し、定義点を明示する。 | P1-04 修正 |
| 15 | **Phase 1 範囲の統一**: 7 命令（Unreachable 含む）。inventory の Unreachable は Phase 1 へ、`i64.const` は Phase 2/4 のまま。fixtures では **A11/A12 は Phase 2 の入力**として扱い、**E04/E05 は Phase 1 の fallback モード**（非 strict）で実行する。A09（到達不能 block）は Phase 1 適格。 | P1-05 修正 |
| 16 | **適格性**: 型（i32/i64 のみ）・結果個数・可変 local・非パラメータ local.get を関数レベルで判定し、理由キーを記録する。 | P1-06 修正 |
| 17 | **効果順序**: movable でない演算（制御を含む）の DFS pos を狭義単調検査。`pos` の振り直しは禁止。`Effect.nan` を追加（順序制約ではなくビット保持・定数畳み込みの制約）。 | P1-07/P2-12 修正 |
| 18 | **dump v1**: 平坦行を凍結し、構造 op の入れ子行形式も v1 に含める（§7.4）。 | P2-04 修正 |
| 19 | **`--ssa` と Legacy 専用フラグ**: 併用は明示エラー。`TranspileConfig` は不変、`TranspileOutput`/`TranspileStats` の加算のみ。 | P2-03/P2-13 修正 |
