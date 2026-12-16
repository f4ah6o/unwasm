# 旧文字列出力経路の棚卸し（Phase 0）

> **Phase 14 完了注記**: 本稿の Phase 0 定量・棚卸しは履歴記録である。Phase 14 で
> `emitter_func.mbt` / `eval_ir.mbt` / `recover_expr.mbt` / `loop_store.mbt` / `dce.mbt` /
> `opt_range.mbt` と `Inline(String)` 等の旧文字列経路・Legacy 切替を撤去した。
> 現在の再導入防止検査は `docs/ssa/audit/legacy_paths_audit.sh`（CI 実行）と
> `docs/ssa/design.md` §12.34 を参照。以下の表は撤去前の基準を示す。

対象: `3f5622bd1a6480040058c26ae583ce73bea1102c`（origin/main）。目的は Phase 14 で「`Inline(String)` と、任意のコード文字列で演算を隠す同等経路」を
漏れなく廃止できるようにするための現状固定である。本稿の数値は再実行可能（末尾 §6）。

## 1. 判定基準

| 分類 | 定義 | 扱い |
|---|---|---|
| **(A) 移行対象** | Wasm の演算・制御・評価順序・トラップ・効果を任意の MoonBit コード文字列として組み立て、後段で連結・再解釈・再埋め込みする経路 | Phase 1〜14 で型付き IR / AST へ移行し、**新経路に同種の経路を作らない** |
| **(B) 存置可** | 識別子、型名、ラベル名、定数・データリテラル、診断コメント、JSON メタデータ、`moon.mod`/`moon.pkg`、モジュール外枠、レガシー runtime 本体テンプレート（補間 0 の固定文字列） | 最終描画器と外枠生成に残す |
| **(C) 判定不能** | 製品の出力経路ではないが、生成コード文字列を入力・期待値として消費するもの（テスト期待値 86 件、`tools/common/codegen.mbt` の再パース、`tools/roundtrip/expr_gen.mbt` の render 等） | 製品からの撤去対象ではないが、描画器の出力テキストを実質的な外部契約にしている。Phase 1 で扱いを明記し、Phase 11 のゴールデン更新時に同時に見直す |

## 2. 定量（数値は Phase 0 時点の worktree に対する静的走査の実測。再計算は §6 の手順で可能）

| 項目 | 実測 |
|---|---|
| `Instr` variant 総数 | **265**（`emit_instr` 未処理 0） |
| `emit_instr` 行数 / 区間 | 1,791 行（関数定義を含む区間 `emitter_func.mbt:1544–3334`。関数本体は 1544–3332 の 1,789 行） |
| `emit_instr` 内の文字列補間 | **342**（`emitter_func.mbt` 全体で 402） |
| `self.line(` 呼び出し（→ `Emit(String)`） | **58** |
| `push_val*` / `push_mat*` 呼び出し（式文字列） | **60** |
| 式ビルダ closure（`fn(a) -> String` 系）の生成点 | **101** closure / 100 呼び出し / 64 distinct テンプレート |
| `emit_instr` の arm 分類 | 259 arm / 265 variant。closure family へ委譲する variant **100**、直書き **165**、1 行委譲 arm **55**（監査スクリプト §8） |
| `String + String` 連結のうち式組み立て（★基準） | **14 行**（`eval_ir.mbt` 9、`emitter_func.mbt` 5。`emitter_pkg.mbt:13` は定数データで ★外。総連結 39 行のうち） |
| 文字列長 `<= 240` に依存する分岐 | 3（`emitter_func.mbt:870,930,3646`） |
| レガシー runtime テンプレート内の補間 | **0**（`emitter_rt.mbt` の `#|` 1,214 行は完全固定。B の根拠） |
| 旧 IR の文字列ノード | `EvalStmt::Emit`/`Bind(_, String)`、`PureExpr::Inline`、`EvalCondition::Predicate`、`EvalOperand::Atom`、`RuntimeRead::Load(_, addr: String)` |
| C 分類: 生成コード文字列を期待値・入力にする箇所 | `wasm2moon_test.mbt` の `contains(...)` **86** 件、`tools/common/codegen.mbt`、`tools/roundtrip/expr_gen.mbt` |

## 3. 主要な A 経路（全 39 経路のうち構造上重要なもの）

| # | 箇所 | 内容 | 危険度 |
|---|---|---|---|
| A-01 | `eval_ir.mbt:19` `EvalStmt::Emit(String)` | 文 1 行まるごと。構文構造と演算文の区別なし | 高 |
| A-02 | `eval_ir.mbt:15` `EvalStmt::Bind(ValueId, String)` | 式の文字列束縛（Phase 14 明示対象） | 高 |
| A-03 | `eval_ir.mbt:188` `PureExpr::Inline(String)` | 型付き `PureExpr` の唯一の抜け道（`Complement`/`Count64`/`Reference` 等は型付き） | 最高 |
| A-07/A-08 | `eval_ir.mbt:36–88` `render_region` / `eval_ir.mbt:209–235` `expr_text` | 最終描画器が式組み立てを兼ね、`"(\{arg}).lnot()"` のように再帰的に文字列を埋め込む | 高 |
| A-14 | `emitter_func.mbt:763` `line(String)` | 58 箇所の文テキスト生成 | 高 |
| A-15 | `emitter_func.mbt:858` `push_val_recover(expr : String)` | 240 文字以下なら `Inline`、超えると実体化。**文字数が IR 構築判断**。Phase 11 で SSA 側は文字数判定を廃止（§7）。この Legacy 実装は Phase 14 撤去まで残置 | 高 |
| A-17 | `emitter_func.mbt:921` `push_val_bool(cmp_expr : String)` | 同じ式を `@rt.b2i(<cmp>)` と `Some("(" + cmp + ")")` の 2 テキストで保持 | 高 |
| A-23/A-24 | `emitter_func.mbt:1131` `emit_branch` / `:1190` `emit_return_stmt` | 分岐・return の文字列生成 | 中 |
| A-25〜A-31 | `emitter_func.mbt:1218–1523` | アドレス式・load/store・atomic・呼び出し式・多値束縛の文字列生成 | 中 |
| A-32 | `emitter_func.mbt:3335–3442` `emit_un/bin/i32_cmp/i64_cmp` | **`f : (String) -> String` コールバック**で式を生成（100 呼び出し）。Phase 14 が名指しする「コールバック」 | 最高 |
| A-33 | `emitter_func.mbt:1544–3334` `emit_instr` | 1,791 行（関数定義を含む区間）・265 variant の最大経路。closure family へ委譲 100 variant、直書き 165 variant（監査スクリプト §8） | 最高 |
| A-34 | `emitter_func.mbt:1083` `try_emit_pure_if_branch` | 値を返す `if` 式を文字列連結で生成 | 中 |
| A-35 | `emitter_func.mbt:3556` `is_trivially_pure_atom(expr : String)` | **生成済みコード文字列を字句走査して純粋性を判定**（`select_operand` から）。テキスト再解釈による意味判断 | 最高 |
| A-36 | `emitter_func.mbt:3637` `recover_not` | `arg.length()+9 > 240` で分岐し `"(\{arg}).lnot()"`。Phase 11 で SSA 側は文字数判定を廃止（§7）。この Legacy 実装は Phase 14 撤去まで残置 | 中 |
| A-38 | `emitter_pkg.mbt:10` `eval_const_expr_mbt` | グローバル初期値式の文字列生成 | 低 |

残り（A-04〜A-06、A-09〜A-13、A-16、A-18〜A-22、A-26 以降の詳細、A-37、A-39）は Phase 0 のローカル詳細記録に全件記載済み（本 PR には含めない）。

## 4. 新経路で禁止するもの（再導入防止）

- `Inline(String)` / `Raw(String)` / `Embed(String)` 等、任意コード文字列を IR・AST に持ち込むノード。
- 式を `String` 型で受け渡すビルダ API（コールバック含む）。演算は型付き opcode と値 ID で表現する。
- 生成済み文字列の字句走査による純粋性・移動可能性・長さ判定。
- 演算の文字列連結（`+` / 補間）による式組み立て。文字列化は Pretty Printer の最終出力のみ。
- Phase 14 完了時に次の再導入防止検査を CI に入れる:
  - `eval_ir.mbt` / `recover_expr.mbt` / `loop_store.mbt` / `dce.mbt` など旧経路ファイルの削除確認
  - `Inline(`・`Raw(`・`Emit(String` の grep が 0 であること
  - 新 IR/AST パッケージに `String` を演算表現に使うフィールド・引数が無いこと（診断・識別子・テンプレートは除外リストで明示）

## 5. B / C の扱い

- **B（存置）**: 生成パッケージの `moon.mod`/`moon.pkg`、`rt/*.mbt` テンプレート、`boot/*` の外枠、識別子・型名・JSON メタデータ・診断コメント。
  これらは「入力 Wasm の演算を文字列で隠す」ものではなく、固定テンプレートとデータである。
- **C（判定不能）**: 既存テストの `contains` 期待値は生成テキストの契約。新経路の出力は Legacy と同一テキストである必要はないが、
  `funcs.mbt` の外枠（`///|` 区切り、`pub fn`、シグネチャ）と呼び出し規約は維持する。新経路用のテストは「振る舞い + 署名 + 決定的 dump」で検証し、
  既存の Legacy 期待値を書き換えない。

## 6. 再現（監査スクリプト）

本稿の定量値は次のスクリプトで再計算できる（リポジトリルートで実行。読み取り専用）:

```bash
bash docs/ssa/audit/legacy_paths_audit.sh
```

出力セクション:
1. 対象ファイル行数
2. `String + String` 連結の残存（式組み立ての内訳は §2 の★基準で人が分類）
3. 文字列補間 `\{...}` の数（`emitter_func.mbt` 全体 402 / `emit_instr` 区間 342 を含む）
4. `Emit` / `line()` / `push_*` / `bind_value` / `region.push` の呼び出し点数（58 / 60 等）
5. 式ビルダ closure の数と `emit_*` 呼び出し数（101 / 100）
6. `String` 引数で式を受け渡す関数の一覧
7. `Instr` variant 数と `emit_instr` の未処理数（265 / 0）
8. `emit_instr` の arm 分類（259 arm / 265 variant、closure 委譲 100 / 直書き 165 / 1 行委譲 55）
9. 生成 MoonBit 構文の出現数

このスクリプトは旧経路の現状固定用であり、Phase 14 で旧経路を撤去した後は
「A 経路が 0 件であること」の再導入防止検査に転用する。

## 7. Phase 11 時点の 240 文字判定の扱い（A-15 / A-36 / A-39）

Phase 11 「式復元の改善」では、**SSA 経路の式復元判断から文字列長 240 のヒューリスティックを
完全に排除した**。SSA の `expr` は `internal/ssa_pass/expr_plan.mbt` で、使用回数（lower の
実体化回数の重み込み）・定義/使用 Region・支配関係・式コスト（ノード数）・深さ・関数全体の
予算からインライン化を決める（design §12.31）。判断に式の描画文字数は一切使わないため、
240 文字を超える純粋な単一使用式（例: v128 定数 3 個と xor 2 個）もコスト上限内なら展開される
（`internal/moon_backend/phase11_wbtest.mbt` と e2e S-EXPR-simd で固定）。

Legacy 経路（`emitter_func.mbt` の `push_val_recover` / `push_val_bool` / `recover_not`）の
`expr.length() <= 240` は **Phase 11 では変更せず残置**する。理由:

- Legacy は式を `String` として保持する旧合成器であり、Phase 14 で撤去予定の移行専用経路
  である（本稿 §1 / design §2）。ここで 240 を「AST ノード数・深さ」へ置換するには、生成済み
  文字列を字句解析してノード数を推定する必要があり、A-35「生成済みコード文字列の字句走査で
  純粋性を判定」と同じ再解釈を増やすことになる。A 経路の撤去方針と逆方向の変更なので行わない。
- Legacy の挙動・ゴールデン・既存の `wasm2moon_test` の文字列契約を Phase 11 で変えない。
  240 は文字列式の初期安全策であり、SSA 経路の意味保存・最適化判断には流入しない。
- 撤去手順: Phase 14 で `eval_ir.mbt` / `recover_expr.mbt` / `loop_store.mbt` / `dce.mbt` と
  ともに Legacy 経路を削除する際、`push_val_recover` / `push_val_bool` / `recover_not` と
  この 240 判定も削除する。残存中はこの節と A-15 / A-36 / A-39 の備考を更新する。
- 再導入防止: SSA の `internal/ssa_pass` / `internal/moon_backend` に文字列長で式復元を
  判断する分岐を追加しない（`expr.length()` 型の判断を grep で 0 件にする検査は Phase 14 の
  再導入防止 CI に含める）。`docs/ssa/audit/legacy_paths_audit.sh` の「文字列長に依存する分岐
  3」は Legacy 側の件数のみを数える（SSA 側は 0）。

## 8. Phase 14 撤去結果（2026-12-16）

Phase 14 の独立 PR（PR #68 の main マージ後に実施）で以下を撤去した:

- ファイル: `emitter_func.mbt`、`eval_ir.mbt`、`recover_expr.mbt`、`loop_store.mbt`、
  `dce.mbt`、`opt_range.mbt`、`eval_ir_wbtest.mbt`、`loop_store_wbtest.mbt`。
- シンボル: `Inline(`、`Emit(String`、`EvalStmt`、`Raw(String)`、`SsaMode`、
  `enable_opt` / `enable_recover`、`ssa_fallback_*`、`opt_recover_*`、
  `emit_defined_function` はコードから 0 件（履歴コメント除く）。
- API/CLI: `SsaMode`、`SsaOptions.mode` / `strict`、`TranspileConfig.enable_opt` /
  `enable_recover`、`--ssa` / `--ssa-strict` / `--no-opt` / `--no-recover` / `--recover`。
- 共有部分: `module_plan.mbt`（モジュール計画・到達関数 DCE）と `emitter_pkg.mbt`
  （runtime/boot/chunk 外枠）に集約。最終レンダリングは `internal/moon_ast` の Pretty Printer のみ。
- 再導入防止: `docs/ssa/audit/legacy_paths_audit.sh` を CI（`Stable Check`）で実行し、
  旧ファイル・旧シンボル・旧切替が 1 件でもあれば失敗する。
- 検証: `moon test --target all`、`moon prove` 48 goals、`tools/ssa_e2e --self-check`
  305 cases / 2,861 cells / self_check 1,323、`tools/roundtrip` 1,380/1,380、
  `tools/eval_order_regression` 48/48。

## 付録 A. A 経路 全 39 件（演算の文字列化＝移行対象）

再実行: `bash docs/ssa/audit/legacy_paths_audit.sh`（§2 の定量と §8 の arm 分類を含む）。

| # | 箇所 | 関数 / ノード | 生成物 | 呼び出し元 / 供給元 | 判定 |
|---|---|---|---|---|---|
| A-01 | `eval_ir.mbt:19` | `EvalStmt::Emit(String)` | 文 1 行まるごと（`{`, `}`, `if …{`, `let …`, `abort(…)`） | `emitter_func.mbt:764`（`line()`）経由 58 箇所 | **A** |
| A-02 | `eval_ir.mbt:15` | `EvalStmt::Bind(ValueId, String)` | `let value_n = <式文字列>` | `bind_value()` 呼び出し **5 箇所**（`eval_ir.mbt:132,168` / `emitter_func.mbt:883,941,3647`） | **A** |
| A-03 | `eval_ir.mbt:188` | `PureExpr::Inline(String)` | 式文字列そのもの | `emitter_func.mbt:871`（`push_val_recover`）、`emitter_func.mbt:931`（`push_val_bool`） | **A** |
| A-04 | `eval_ir.mbt:109` | `EvalCondition::Predicate(String)` | `if <条件文字列> { … }` の条件 | `emitter_func.mbt:1927`（`Select` arm） | **A** |
| A-05 | `eval_ir.mbt:103` | `EvalOperand::Atom(String)` | `Choose` の両辺・`Nonzero` の被演算子 | `eval_ir.mbt:130`（`select_operand`） | **A** |
| A-06 | `eval_ir.mbt:140` | `RuntimeRead::Load(String, String)` | `rt.mem.<method>(<addr>)`：**method 名（B 相当）＋ addr 式（A）** の混在 | `emitter_func.mbt:1290`（`emit_mem_load`） | **A**（addr 部） / B（method 名） |
| A-07 | `eval_ir.mbt:36–88` | `render_region` | `ParallelCopy`→`let _br_i = …` / `s_… = _br_i`、`Choose`→`let value_n = if <cond> { <lhs> } else { <rhs> }`、`Snapshot`→`let value_n = rt.g_N` 等、`Bind`→`let value_n = <expr>` | `emit_defined_function:3545` | **A** |
| A-08 | `eval_ir.mbt:209–235` | `expr_text` | `Reference`→名前、`Parameter`→`l_N`、`Slot`→`s_…`、`Complement`→`(<arg>).lnot()`、`Count64`→`(<arg>).clz()/ctz()/popcnt()`、`Inline`→**そのまま** | `flush_stack:786` / `flush_trapping_stack:834` / `pop_slot_meta:1004` / `emit_instr` 内 6 箇所（`2991,3002,3037,3048,3086,3104`） | **A** |
| A-09 | `eval_ir.mbt:24–33` | `FuncEmitter::bind_value(ty, expr: String)` | `Bind(id, expr)` を region へ | 5 箇所（上記 A-02） | **A** |
| A-10 | `eval_ir.mbt:113–119` | `EvalOperand::code() -> String` | `Atom(text)`→text / `Bound(id)`→名前 | `render_region:57,66,67` | **A** |
| A-11 | `eval_ir.mbt:123–135` | `select_operand(ty, text: String, meta)` | テキストが atom なら `Atom`、そうでなければ `bind_value` で実体化 | `emitter_func.mbt:1922,1923,1929`（`select` arm） | **A** |
| A-12 | `eval_ir.mbt:238–251` | `pop_operand(...) -> (String, ExprId, StackMeta)` | 被演算子式文字列 | `I32Xor`/`I32WrapI64`/`I64ExtendI32S` 等 | **A** |
| A-13 | `eval_ir.mbt:91–99` | `physical_slot(depth, ty)` | `s_i32_7` 等 | 5 箇所（`eval_ir:43,47,220` / `emitter_func:759` ＋定義 1） | B（識別子）だが **A と同居** |
| A-14 | `emitter_func.mbt:763–765` | `FuncEmitter::line(s: String)` | `Emit(s)` | **58 箇所**（§3.4 に全列挙） | **A** |
| A-15 | `emitter_func.mbt:858–895` | `push_val_recover(vt, expr: String, …)` | 短ければ `Inline(expr)`、長ければ `bind_value` | 60 箇所（`push_val*`/`push_mat*` 合計） | **A** |
| A-16 | `emitter_func.mbt:898–919` | `push_val_full(...)` | 同上（recover なし） | 多数 | **A** |
| A-17 | `emitter_func.mbt:921–953` | `push_val_bool(cmp_expr: String, …)` | `@rt.b2i(<cmp>)` を**文字列連結で生成**（L927）、`bool_expr: Some("(" + cmp_expr + ")")`（L935） | 比較系・`ref.is_null` | **A** |
| A-18 | `emitter_func.mbt:955–963` | `push_val(vt, expr: String, …)` | 同上 | 多数 | **A** |
| A-19 | `emitter_func.mbt:965–993` | `push_mat_fact` / `push_mat` | `s_… = <expr>` を直接 `line()`（L973） | `TableGrow`/`MemoryGrow`/atomic load/`bind_call_results`(単値) | **A** |
| A-20 | `emitter_func.mbt:995–1033` | `pop_slot_meta` / `pop_slot_cond` / `pop_slot_full` / `pop_slot` | `(String, …)` を返す | 全命令 arm（100 箇所超） | **A** |
| A-21 | `emitter_func.mbt:780–826` | `flush_stack` | `s_… = <expr>`（L789） | 分岐・return・block/loop/if・drop | **A** |
| A-22 | `emitter_func.mbt:828–856` | `flush_trapping_stack` | `s_… = <expr>`（L837） | `Drop`/`LocalSet`/`GlobalSet` 等 | **A** |
| A-23 | `emitter_func.mbt:1131–1166` | `emit_branch` | `continue <label>~`（L1159）/ `break <label>~`（L1161）＋ `ParallelCopy` | `Br`/`BrIf`/`BrTable` | **A** |
| A-24 | `emitter_func.mbt:1190–1216` | `emit_return_stmt` | `return`（L1197）/ `return <src>`（L1201）/ `return (a, b)` を StringBuilder（L1205–1213） | `Return`/関数末尾 | **A** |
| A-25 | `emitter_func.mbt:1218–1235` | `emit_addr_opt(...) -> (String, I32Fact)` | `(<base> + <offset>)`（L1230）/ `@rt.mem_addr(<base>, <offset>)`（L1232） | 全メモリ・atomic 命令 | **A** |
| A-26 | `emitter_func.mbt:1259–1295` | `emit_mem_load` | `Load(method, addr)` | 14 load 系 | **A** |
| A-27 | `emitter_func.mbt:1297–1330` | `emit_mem_store` | `rt.mem.<m>(<addr>, <val_expr>)`、`<v>.to_int()`（L1326–1327） | 9 store 系 | **A** |
| A-28 | `emitter_func.mbt:1332–1417` | `emit_atomic_load_opt` / `emit_atomic_store_opt` | `rt.mem.<m>(<addr>)`（L1370）/ `(<addr>, <val_expr>)`（L1413–1414） | 64 atomic 系 | **A** |
| A-29 | `emitter_func.mbt:1419–1446` | `emit_call_expr(...) -> String` | 直接呼び出し `<mbt_name>(rt, …)` / 間接 `(rt.fn_sig_K[i])(rt, …)`（L1437） | `Call`/`CallIndirect` | **A** |
| A-30 | `emitter_func.mbt:1448–1478` | `bind_call_results(results, call_expr: String)` | 0 件 `line(call)` / 1 件 `push_mat` / 多値 `let (a, b, c) = <call>`（L1459–1477） | `Call`/`CallIndirect` | **A** |
| A-31 | `emitter_func.mbt:1480–1523` | `emit_atomic_rmw` / `emit_atomic_cmpxchg` | `rt.mem.<m>(<addr>, <v>.to_int()).to_int64()` 等 | 64 atomic 系 | **A** |
| A-32 | `emitter_func.mbt:3335–3442` | **`emit_un` / `emit_un_trapping` / `emit_un_fact` / `emit_bin` / `emit_bin_fact` / `emit_i32_cmp` / `emit_i64_cmp`** | **`f : (String) -> String` / `f : (String, String) -> String` のコールバックで式を生成** | **100 呼び出し点・101 closure** | **A（最重要）** |
| A-33 | `emitter_func.mbt:1544–3334` | `emit_instr`（**1,791 行**） | `Instr` 全 265 variant の式・文文字列 | `emit_instrs:1538` | **A（最大経路）** |
| A-34 | `emitter_func.mbt:1083–1121` | `try_emit_pure_if_branch(...) -> (String, ValFact, OptStats)?` | 値を返す `if` の枝から式文字列を取り出す | `If` arm（L1697,1698） | **A** |
| A-35 | `emitter_func.mbt:3556–3618` | **`is_trivially_pure_atom(expr: String)`** | **生成済みコード文字列を字句走査して「識別子 or 数値リテラル」判定** | `eval_ir.mbt:129`（`select_operand`） | **A（危険）** |
| A-36 | `emitter_func.mbt:3637–3652` | `recover_not(source, arg: String, fact)` | 長い場合 `"(\{arg}).lnot()"` を `bind_value`（L3647）、`arg.length()+9 > 240` 判定（L3646） | `I32Xor`/`I64Xor` arm | **A** |
| A-37 | `emitter_func.mbt:3443–3554` | `emit_defined_function` の**本体描画部**（`render_region(out, fe.region)` L3545、`abort("unreachable")` L3547） | 関数本文 | `transpile`（`emitter_pkg.mbt:1453`） | **A**（宣言部は B） |
| A-38 | `emitter_pkg.mbt:10–22` | `eval_const_expr_mbt(expr, vt) -> String` | グローバル初期値式：`<n>`, `<n>L`, `Float::reinterpret_from_int(<bits>)`, `(<bits>L).reinterpret_as_double()`, `-1`, `rt.g_N` | `emit_boot_files:805` | **A（小規模）** |
| A-39 | `emitter_func.mbt:867` / `:929` / `:3646` | `expr.length() <= 240` による inline/実体化の切替 | （隠れ経路） | 描画後の文字数で IR 構築を変える。Phase 11 で **SSA 経路（`expr`）は文字数判定を使わず**、使用回数・Region・支配・ノード数・深さ・予算で判断する（design §12.31）。Legacy 文字列経路の 240 は Phase 14 で撤去するまで残置（§7）。**文字列長を契約に残すと `Inline(String)` 復活の口実になる** | **A** |

## 付録 B. B 経路 全 23 件（存置可）

| # | 箇所 | 関数 / 領域 | 生成物 | 存置理由 |
|---|---|---|---|---|
| B-01 | `emitter_rt.mbt:238–1021` | `emit_rt_memory()` | `rt/memory.mbt` 全体（`Memory` 構造体、ロード/ストア、BCE 検査、atomic ヘルパ） | 入力モジュール非依存の**固定テンプレート**（`#\ |
| B-02 | `emitter_rt.mbt:1022–1461` | `emit_rt_ops()` | `rt/ops.mbt` 全体（`b2i`, `i32_div_s`, `i32_rotl`, 変換、飽和、atomic RMW 等） | 同上。**演算実装を含むが「ランタイム本体のテンプレート」として契約が除外** |
| B-03 | `emitter_rt.mbt:69–78` | `valtype_to_mbt` | `Int` / `Int64` / `Float` / `Double` / `Unit` | 型名（識別子） |
| B-04 | `emitter_rt.mbt:81–91` | `valtype_zero` | `0` / `0L` / `0.0F` / `0.0` / `-1` | ゼロ初期化の定数リテラル（データ）。AST では `Const` ノード |
| B-05 | `emitter_rt.mbt:121–139` | `results_to_mbt` | `Int` / `Unit` / `(Int, Int)` | 型（多値はタプル型） |
| B-06 | `emitter_rt.mbt:141–154` | `fn_type_to_mbt` | `(Runtime, Int) -> Int` | 関数型の描画 |
| B-07 | `emitter_rt.mbt:93–119` | `valtype_tag` / `sig_key` | `i32_to_i32` 等のシグネチャキー | メタデータ用キー |
| B-08 | `emitter_rt.mbt:156–236` | `sanitize_ident` | `w_…`（予約語・先頭数字の回避） | 識別子生成。**Phase 14 後も必要**（AST の `Ident` 生成に再利用） |
| B-09 | `emitter_pkg.mbt:78–682` | `emit_rt_runtime(m, plan)` | `rt/runtime.mbt`：`MEM_SHARED`、`Host`、`Overrides`、`Runtime`、`Runtime::new`、table/bulk ヘルパ、`Snapshot` と serialize | **モジュール外枠**。per-module の `g_N` / `fn_sig_K` / import field / table limits は識別子・データ。ヘルパ部は `#\ |
| B-10 | `emitter_pkg.mbt:683–1009` | `emit_boot_files(m, plan)` | `boot/moon.pkg`、`boot/register.mbt`（`rt.func_packed[i] = …`、`rt.fn_sig_K[i] = …`、`apply_overrides`、global/elem/data 初期化、start 呼び出し）、`boot/module.mbt`（`Module::new/snapshot/restore`＋export wrapper） | **モジュール外枠＋データ初期化**。演算（Wasm 命令列）ではない |
| B-11 | `emitter_pkg.mbt:1079–1418` | `emit_w2m_meta_json` | `w2m_meta.json`（関数・シグネチャ・呼び出しグラフ） | 診断・メタデータ |
| B-12 | `emitter_pkg.mbt:1010–1031` | `json_escape_str` | JSON 文字列エスケープ | データ |
| B-13 | `emitter_pkg.mbt:1420–1495` | `transpile` | ファイル名（`rt/memory.mbt`, `chunk_000/funcs.mbt` …）、`moon.mod`、`moon.pkg`（`warnings = "-1-2-10-14-15-37"`） | 外枠 |
| B-14 | `emitter_pkg.mbt:24–34` | `chunk_pkg_name` | `chunk_000` … | 識別子 |
| B-15 | `emitter_pkg.mbt:36–51` | `emit_bytes_literal_slice` | `b"\x00\x01…"` | データリテラル。※AST 化するなら `Const::Bytes`（§8） |
| B-16 | `emitter_pkg.mbt:2–8` | `eval_const_i32` | データセグメントのオフセット値 | データ |
| B-17 | `emitter_pkg.mbt:53–76` | `compute_snapshot_schema_hash` | schema hash 整数 | メタデータ |
| B-18 | `emitter_pkg.mbt:1033–1046` | `func_ref_symbol` | `host.<field>` / `f_N` | シンボル名 |
| B-19 | `emitter_pkg.mbt:1048–1077` | `collect_fn_meta_edges` | 呼び出しグラフ集合（文字列生成なし） | 解析 |
| B-20 | `emitter_func.mbt:745–760` / `1124–1129` / `eval_ir.mbt:8–10,91–99` | `slot_name` / `next_label` / `ValueId::name` / `physical_slot` | `s_i32_0`, `b0`, `l0`, `ifc0`, `value_0` | 識別子 |
| B-21 | `emitter_func.mbt:3503–3543` | `emit_defined_function` の**宣言部** | `// wasm func #N: name`（診断）、`///\ | **B** |
| B-22 | `wasm2moon.mbt:2–15` | `summarize` | CLI 用サマリ文字列 | 診断 |
| B-23 | `tools/spec_runner/main.mbt` / `tools/verify_override/harness.mbt:322–486` | 検証ハーネス生成 | spec ランナー `.mbt`、diff ハーネス `.mbt`、`verify/moon.pkg` | 検証資材（製品の Wasm 変換ではない）。ただし**MoonBit ソースを生成する**ため AST 再利用候補（§10 疑義 10） |

## 付録 C. C 経路 全 5 件（判定不能 = テキスト契約）

| # | 箇所 | 内容 | Phase 1 の扱い |
|---|---|---|---|
| C-01 | `wasm2moon_test.mbt`（26 test / `contains()` **86** / `assert_true` 90 / `assert_eq` 49） | **生成コードの部分文字列を期待値として固定**（例: `"let value_0 = @rt.i32_div_s("`, `"(l_0 << 3)"`, `"let l_0 : Int = p_0"`, `"if l_1 != 0"`, `"s_i32_0 = (l_0 + (7))"`, `"(rt.fn_sig_0[0])(rt, l_0)"`） | **Phase 1 のゴールデンとして流用**。新描画器はまず**同じ部分文字列を出す**ことを合格条件にする |
| C-02 | `eval_ir_wbtest.mbt:1–19` | `render_region` の**完全一致**期待値（`"let _br_0 = s_i32_1\n…"`) | そのまま存置（Phase 14 で削除対象） |
| C-03 | `tools/common/codegen.mbt:75–126, 193–243, 302–404` | **生成テキストの再パース**：`parse_chunk_funcs`（`"pub fn f_"` 前方一致）、`rewrite_register_mbt`（`@chunk_NNN.f_MMM`）、`gen_register_js`（`rt.fn_sig_N[s] = @chunk_NNN.f_MMM`） | **出力フォーマットを「テキスト契約」として文書化**。Phase 1 では format を変えない |
| C-04 | `tools/roundtrip/expr_gen.mbt:83–126`（Phase 3 のテストコーパス生成器） | **既に typed AST**（`ExprI32/ExprI64/ExprBool`）を持つが、**演算子が String**（`I32Bin(String, …)`）、`mbt_body: String` を**構築時に確定**、`render() -> String` | **参考実装として読む**。共有するなら `Op`  enum だけ切り出す（§10 疑義 9） |
| C-05 | `docs/roundtrip/rules.md`（復元規則 R01–R05/IF_EXPR を MoonBit 式文字列で記述） | 設計文書。将来 AST 化すると記述が「AST ノード」に変わる | Phase 1 の契約文書に合わせて更新（実装とは独立） |
