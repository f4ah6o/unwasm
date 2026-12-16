# Wasm 全対応命令の棚卸し表（Phase 0）

- 基準 SHA: `3f5622bd1a6480040058c26ae583ce73bea1102c`（origin/main、PR #25 merge）
- 成果物: 本ファイル（人間向け）と [inventory.tsv](inventory.tsv)（TSV・ヘッダ付き・265 行）
- 目的: 全対応 Wasm 命令を、Legacy 経路の実装位置・最適化/復元規則への関与・既存テスト・必要エフェクト・移行 Phase に対応付ける。未分類ゼロを確認する。
- 再生成・検算の方法は本ファイル §1 のとおり（`ast.mbt` から variant を機械抽出し、TSV と集合一致・行数一致を検査する）。Phase 0 の検算スクリプトはローカル記録であり本 PR には含めない。

## 0. サマリ

- **Instr variant 総数: 265**（ast.mbt の `enum Instr` を機械抽出）
- **表の行数: 265**（variant 名の集合・順序が ast.mbt と完全一致。検算は §1 の方法で再現可能）
- **未分類: 0**（全行が category / effects / phase / notes を持つ）
- 実装: 全 265 variant に対応する `emit_instr` の match 腕が存在（265 variant / 259 腕。F32/F64 の比較 6 組が `F32Eq | F64Eq` 形式の共有腕）
- decoder: 全 265 variant に対応する opcode 生成が存在。SIMD (0xFD) は decoder が `unsupported opcode` で拒否（**未対応**）
- Phase 別: Phase 1=7, Phase 2=5, Phase 3=5, Phase 4=65, Phase 6=72, Phase 7=44, Phase 8=67（Unreachable は design §15-4 で Phase 1）
- Phase 8 atomic 67 件は strict SSA で全件対応済み（§13）。SIMD 236 件は `docs/simd/inventory.tsv` で別集計する（合算しない）。
- 注記: Phase 8 で更新した atomic 67 行の SSA テスト・注記列は [inventory.tsv](inventory.tsv) と本ファイル §13 を正とする（§2 の Phase 0 表は Legacy 時点の記録）。

## 1. 検算（要約。生ログは commands.txt）

```text
$ awk '...' ast.mbt | wc -l                # enum Instr の variant 行
265
$ node scripts/gen.mjs の機械照合
{ "astVariants": 265, "tsvRows": 265, "setEqual": true, "unclassified": 0 }
$ # TSV の各 emit_arm 行が variant 名を含むか（全行照合）
arm line variant mismatch: []
$ # opcode の重複・欠落
opcodes 265 / rows 265 / missingOpcode []
```

- 内訳の合計: control=11 + reference=3 + parametric=2 + variable=5 + table=8 + memory=29 + const=4 + cmp-i32=11 + cmp-i64=11 + cmp-f32=6 + cmp-f64=6 + num-i32=18 + num-i64=18 + num-f32=14 + num-f64=14 + conv=25 + signext=5 + trunc-sat=8 + atomic=67 = 265

## 2. 分類内訳

| category | 件数 | 主な対象 |
|---|---:|---|
| 制御 (`control`) | 11 | Unreachable/Nop/Block/Loop/If/Br/BrIf/BrTable/Return/Call/CallIndirect |
| 参照 (`reference`) | 3 | RefNull/RefIsNull/RefFunc |
| parametric (`parametric`) | 2 | Drop/Select |
| 変数 (`variable`) | 5 | LocalGet/Set/Tee, GlobalGet/Set |
| テーブル (`table`) | 8 | TableGet/Set/Size/Grow/Fill/Copy/Init, ElemDrop |
| メモリ (`memory`) | 29 | 14 loads + 9 stores + size/grow/init/drop/copy/fill |
| 定数 (`const`) | 4 | I32/I64/F32/F64Const |
| i32 比較 (`cmp-i32`) | 11 | i32.eqz/eq/ne/lt_s/lt_u/.../ge_u (11) |
| i64 比較 (`cmp-i64`) | 11 | i64.eqz/eq/ne/lt_s/.../ge_u (11) |
| f32 比較 (`cmp-f32`) | 6 | f32.eq/ne/lt/gt/le/ge (6) |
| f64 比較 (`cmp-f64`) | 6 | f64.eq/ne/lt/gt/le/ge (6) |
| i32 数値 (`num-i32`) | 18 | clz..rotr (18) |
| i64 数値 (`num-i64`) | 18 | clz..rotr (18) |
| f32 数値 (`num-f32`) | 14 | abs..copysign (14) |
| f64 数値 (`num-f64`) | 14 | abs..copysign (14) |
| 変換 (`conv`) | 25 | wrap/extend/trunc/convert/demote/promote/reinterpret (25) |
| 符号拡張 (`signext`) | 5 | i32/i64.extend8/16/32_s (5) |
| 飽和変換 (`trunc-sat`) | 8 | i32/i64.trunc_sat_f32/f64_s/u (8) |
| atomic (0xFE) (`atomic`) | 67 | 0xFE: notify/wait/fence + loads/stores/RMW/xchg/cmpxchg (67) |
| **合計** | **265** | |

## 3. Phase 移行内訳（マスタープロンプト §6 の Phase 1-4,6-8）

| Phase | 件数 | 内容 |
|---|---:|---|
| 1 | 7 | 引数, i32.const, local.get, i32.add/mul, return, unreachable の最小経路（+ Nop。design §15-4） |
| 2 | 5 | local.set/tee, select, 値を返す if, トラップする除算, drop, ホスト副作用の早期試行 |
| 3 | 5 | block/loop/全分岐/早期終了/多値/入れ子（到達不能は Phase 1 へ） |
| 4 | 65 | i32/i64 の算術・論理・比較・計数・シフト・回転・拡張/ラップ（+ 符号拡張） |
| 6 | 72 | f32/f64・比較・丸め・min/max・reinterpret・飽和/通常変換 |
| 7 | 44 | メモリ・拡張・一括操作・グローバル・テーブル・参照・直接/間接/ホスト呼び出し・多値 |
| 8 | 67 | atomic 67 件（strict SSA 対応済み。SIMD 236 件は `docs/simd` で別集計） |

- 判断ルール: 制御は Phase 1/2/3/7、変数は Phase 1/2/7、メモリ・テーブル・参照・グローバル・call は Phase 7、atomic は Phase 8。i32/i64 の整数系と符号拡張・wrap/extend は Phase 4、float 系・飽和変換・reinterpret・float 変換は Phase 6。
- マスタープロンプト Phase 4 の「拡張」は i32/i64 の算術拡張と解釈し、sign-extension 5 件を Phase 4 に置いた（Phase 7 の「拡張」はメモリ拡張/一括操作と解釈）。この解釈は疑義 Q11 に記録。
- 個別判断: `Nop` は零効果のため Phase 1 の最小 fixture で許容。`If` は Phase 2 の「値を返す if」で先行し、多値・入れ子は Phase 3 で完成。`Call`/`CallIndirect` は Phase 7 だが、Phase 2 の「ホスト副作用」早期試行で import 呼び出しを先行させる。

## 4. エフェクト属性の語彙

`effects` 列は `;` 区切りの複数属性。**命令自身**の効果を表し、operand 由来のトラップは伝播する（表には operand 伝播の `trap` は原則として含めない。現行 legacy も `StackMeta.may_trap` で伝播させている）。

| token | 意味 |
|---|---|
| `pure` | 観測可能な副作用なし（トラップ可否は trap と別。operand 由来の trap は伝播） |
| `trap` | その命令自身がトラップし得る（未定義/範囲外/除算0/NaN 変換/テーブル・メモリ OOB 等） |
| `mem-r` | 線形メモリ読み（load, atomic load/rmw, size, bulk 系の読み） |
| `mem-w` | 線形メモリ書き（store, atomic store/rmw, grow, bulk 系の書き） |
| `glob-r` | グローバル読み（参照透明でないため snapshot） |
| `glob-w` | グローバル書き |
| `tab-r` | テーブル読み（get/size/copy/init/call_indirect の解決） |
| `tab-w` | テーブル書き（set/grow/fill/copy/init） |
| `elem-r` | elem セグメント読み（table.init） |
| `elem-w` | elem セグメント破棄（elem.drop） |
| `data-r` | data セグメント読み（memory.init） |
| `data-w` | data セグメント破棄（data.drop） |
| `local-r` | ローカル読み。SSA では値参照になり実行時エフェクトではない |
| `local-w` | ローカル書き。SSA では値定義/phi になり実行時エフェクトではない |
| `call` | 関数呼び出し（callee の効果は不明＝保守的に不透明） |
| `reenter` | ホスト再入の可能性（import 呼び出し、atomic wait/notify 等） |
| `sync` | atomic/共有メモリ同期（fence, wait/notify, atomic RMW） |
| `ctrl` | 制御フロー（分岐・終端・構造化領域）。SSA では terminator/region になる |
| `nan` | 浮動小数点の NaN・±0・丸めに敏感な結果 |

補足:
- `pure` は「副作用なし」であり「非トラップ」ではない。例えば `i32.div_s` は `pure;trap`。
- `local-r`/`local-w` は legacy 経路では順序依存だが、SSA では値参照/定義・phi・領域引数に置き換わる。
- `reenter` は `call`（import 先がホストの可能性）と atomic wait/notify に付与。定義済み関数のみへの直接呼び出しは、callee の効果が不明な限り `call` として保守的に扱う。
- `nan` は NaN payload/quieting・±0・丸めに敏感な演算。Wasm 仕様上の NaN 自由度とビット一致を区別し、fast-math は導入しない（マスタープロンプト §6 Phase 6）。

## 5. 実装経路マップ（legacy）

### 5.1 emitter_func.mbt（3652 行）

| 関数 | 行 | 役割 |
|---|---:|---|
| `build_module_plan` | 42 | 型/関数/グローバル/テーブル/メモリの plan 構築。memory64 は無視（Q6） |
| `sat_add_i32` | 349 | chunk 詰め補助 |
| `collect_call_weights` | 359 | SCC 呼び出しグラフ重み |
| `pack_chunks_by_locality` | 409 | chunk 配置 |
| `FuncEmitter::reuse_operand` | 695 | RecoverExpr の元 operand 再利用 |
| `FuncEmitter::push_ref` | 712 | virtual stack push（PureExpr を ExprId 化） |
| `FuncEmitter::line` | 763 | Emit 文を region に追加 |
| `FuncEmitter::commit_pending_check` | 768 | BCE の checked_end 記録 |
| `FuncEmitter::flush_stack` | 780 | pending 式を materialize |
| `FuncEmitter::flush_trapping_stack` | 828 | trapping pending を下から順に materialize（評価順保存） |
| `FuncEmitter::push_val_recover` | 858 | 値 push。may_trap/長式は bind_value で eager 束縛 |
| `FuncEmitter::push_val_full` | 898 | fact 付き push |
| `FuncEmitter::push_val_bool` | 921 | b2i 0/1 と bool_expr の push |
| `FuncEmitter::emit_mem_load` | 1259 | load の BCE/dom/addr 選択 + snapshot |
| `FuncEmitter::emit_mem_store` | 1297 | store の BCE/dom/addr 選択 |
| `FuncEmitter::emit_addr_opt` | 1218 | offset==0/簡約可/…のアドレス生成 |
| `FuncEmitter::record_local_checked_end` | 1237 | dom BCE 用 checked_end 記録 |
| `FuncEmitter::emit_atomic_load_opt` | 1332 | atomic load の整列/BCE 省略 |
| `FuncEmitter::emit_atomic_store_opt` | 1375 | atomic store の整列/BCE 省略 |
| `FuncEmitter::emit_atomic_rmw` | 1480 | RMW（整列は runtime 検査、addr のみ簡約） |
| `FuncEmitter::emit_atomic_cmpxchg` | 1502 | cmpxchg |
| `FuncEmitter::emit_call_expr` | 1419 | 直接呼び出し / fn_sig 経由の選択 |
| `FuncEmitter::bind_call_results` | 1448 | 0/1/多値結果の束縛 |
| `FuncEmitter::emit_instrs` | 1525 | unreachable 打ち切り + region 化 |
| `FuncEmitter::emit_instr` | 1544-3332 | **巨大 match（1549-3331 に 259 腕 / 265 variant）** |
| `FuncEmitter::emit_un` | 3335 | unary 共通 |
| `FuncEmitter::emit_un_trapping` | 3345 | トラップする unary（trunc） |
| `FuncEmitter::emit_un_fact` | 3355 | fact 付き unary |
| `FuncEmitter::emit_bin` | 3373 | binary 共通 |
| `FuncEmitter::emit_bin_fact` | 3384 | fact 付き binary |
| `FuncEmitter::emit_i32_cmp` | 3403 | i32 比較 + LocalCmpI32 pred |
| `FuncEmitter::emit_i64_cmp` | 3423 | i64 比較 + LocalCmpI64 pred |
| `emit_defined_function` | 3443 | 関数出力・ローカル宣言・region 描画 |
| `is_trivially_pure_atom` | 3556 | Module 名/数値リテラル判定（eager/lazy の境界） |
| `FuncEmitter::recover_count` | 3620 | R01 Count64 |
| `FuncEmitter::recover_not` | 3637 | R03 Complement |

### 5.2 その他のファイル

| ファイル | 関与 |
|---|---|
| decoder.mbt:239-605 | opcode → Instr の生成。0xFC/0xFE の sub-opcode、SIMD(0xFD) は未対応 |
| emitter_pkg.mbt:1420 (`transpile`) | モジュール全体の出力。boot 初期化・meta 出力 |
| emitter_pkg.mbt:2-19 | 定数式の別経路（`eval_const_i32` は [I32Const] のみ、`eval_const_expr_mbt` は global 初期値）→ Q12 |
| emitter_rt.mbt:249-1400 | 生成ランタイム（Memory/table/atomic/trunc/div/float ヘルパ） |
| eval_ir.mbt:14-252 | ValueId/ExprId/EvalStmt（Bind/Snapshot/Choose/ParallelCopy/Emit/Region）、Snapshot 読み、read_local、select_operand |
| opt_range.mbt:121-1355 | I32Fact/I64Fact/ValFact、BCE、div トラップ省略、Pred/CmpOp、refine/join/invalidate |
| recover_expr.mbt:7-113 | RecoverExpr（I64Clz/Ctz/Popcnt/ExtendI32S/U/I32WrapI64）、pure-if whitelist |
| loop_store.mbt:5-90 | countdown store の loop 沈下（I32Load/Store の 1 パターン） |
| dce.mbt:2-77 | Call/RefFunc の到達性収集（ref.func の address-taken を保持） |

## 6. 全命令表（265 variant、ast.mbt 出現順をカテゴリごとに掲載）

列: `emit` は `emit_instr` の腕の開始行（`emit_func` は emitter_func.mbt の行）。`helpers` は専用ヘルパー `name@定義行(call:呼出行|arm:腕行)`。`opt`/`recover`/`loop`/`eval` は各ファイルの関与（行番号）。

### 制御 (control) — 11 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `Unreachable` | 0x00 | 1549 | - | - | - | - | - | trap;ctrl | 3 | なし（直接テスト無し） | abort("wasm trap: unreachable") を出力し is_unreachable=true |
| `Nop` | 0x01 | 1553 | - | - | pure-if whitelist(:44-108) | - | - | pure | 1 | なし（直接テスト無し） | no-op（出力なし） |
| `Block` | 0x02 | 1554 | - | collect_modified_locals(:1255)/invalidate_locals(:1273) | - | - | ParallelCopy(:18,39-49) | ctrl | 3 | w2m:44(fib+memory+br_table+call_indirect+host); eval_order:br_if_fallthrough | flush→transfer_base→ラベル付き { }。終端で結果を ParallelCopy、br 到達時は local_facts を invalidate |
| `Loop` | 0x03 | 1607 | - | collect_modified_locals(:1255)/invalidate_locals(:1273) | - | sink_loop_stores(:70-90) の形状判定対象 | ParallelCopy(:18,39-49) | ctrl | 3 | w2m:44(fib+memory+br_table+call_indirect+host); w2m:702(loop invalidate); eval_order:loop_br_if | ラベル付き while true。入口で modified locals を invalidate、loop entry の fact を保存 |
| `If` | 0x04 | 1658 | try_emit_pure_if_branch@1083(call:1697) | refine_locals(:1219)/join_locals(:1245); eff_pred | is_straightline_pure_if_branch(recover_expr:38-113) + try_emit_pure_if_branch(emitter:1083) | - | ParallelCopy(:18,39-49); cond may_trap 時 bind_value(:24-33) | ctrl | 2 | w2m:197(if/else 多値+signext+bulk); w2m:167(br_if flush); eval_order:if_unselected_branch_trap | cond pop→may_trap なら eager 束縛。pure 両枝（params0/results1/straight-line）なら式復元、それ以外は構造化 if/else と refine/join |
| `Br` | 0x0C | 1816 | emit_branch@1131(call:1817) | - | - | - | ParallelCopy(:18,39-49) | ctrl | 3 | w2m:44(fib+memory+br_table+call_indirect+host) | emit_branch（transfer_base+ParallelCopy）後に is_unreachable=true |
| `BrIf` | 0x0D | 1820 | emit_branch@1131(call:1839) | refine_locals(:1219) | - | pattern(:14-31) | ParallelCopy(:18,39-49) | ctrl | 3 | w2m:44(fib+memory+br_table+call_indirect+host); w2m:167(br_if flush); w2m:702(loop invalidate); eval_order:br_if_fallthrough,loop_br_if | cond の bool_expr を b2i elide。fallthrough 側で pred refine |
| `BrTable` | 0x0E | 1843 | emit_branch@1131(call:1849) | - | - | - | ParallelCopy(:18,39-49) | ctrl | 3 | w2m:44(fib+memory+br_table+call_indirect+host) | match idx { i=>branch, _=>default }。常に unreachable |
| `Return` | 0x0F | 1858 | emit_return_stmt@1190(call:1859) | - | - | - | ParallelCopy(:18,39-49) | ctrl | 1 | w2m:44(fib+memory+br_table+call_indirect+host); w2m:406(spec_compliance) | emit_return_stmt。多値は tuple return |
| `Call` | 0x10 | 1862 | emit_call_expr@1419(call:1872);bind_call_results@1448(call:1873) | - | - | - | Emit のみ（結果は eager 束縛） | call;reenter;trap | 7 | w2m:44(fib+memory+br_table+call_indirect+host); w2m:310(override_funcs); w2m:1023(SCC pack); spec:call_m0; eval_order:select_same_const_host_cond | 引数を逆順 pop→flush→emit_call_expr（intra-chunk は直接、cross/import/override は fn_sig 経由）→多値は tuple bind |
| `CallIndirect` | 0x11 | 1875 | bind_call_results@1448(call:1901) | - | - | - | Emit のみ（結果は eager 束縛） | tab-r;call;reenter;trap | 7 | w2m:44(fib+memory+br_table+call_indirect+host); spec:call_indirect_m0-1 | rt.table_get→null/型タグ検査（abort）→fn_sig 動的呼び出し。trap は null/型不一致/OOB |

### 参照 (reference) — 3 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `RefNull` | 0xD0 | 1903 | - | - | - | - | - | pure | 7 | なし（elem の -1 表現経由のみ） | null は -1（Int sentinel）。funcref/externref 共通表現 |
| `RefIsNull` | 0xD1 | 1904 | - | - | - | - | - | pure | 7 | なし（直接テスト無し） | v < 0 を @rt.b2i で 0/1 化 |
| `RefFunc` | 0xD2 | 1908 | - | - | - | - | - | pure | 7 | なし（elem/dce 経由のみ） | 生 wasm func idx を Int 表現（packed ではない）。dce の到達性参照 |

### parametric (parametric) — 2 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `Drop` | 0x1A | 1909 | - | - | - | - | - | pure | 2 | w2m:406(spec_compliance); w2m:451(atomics); w2m:702(loop invalidate); eval_order:trap_before_global_set_and_store | flush_trapping_stack で trapping operand を materialize→ignore()。pending check を commit |
| `Select` | 0x1C | 1915 | - | ValFact::join(opt_range:1201) | - | - | Choose(eval_ir:15,55-71) + select_operand(:123-135) | pure | 2 | w2m:1064(select eager); w2m:917(b2i/shift); w2m:1280(trap ValFact); eval_order:xor_select_trap,shift_select_trap,select_oob_before_div0,select_div0_before_oob,select_same_const_host_cond | 両辺を select_operand で eager 化（trapping なら bind）。結果は Choose 文。fact は両辺 join |

### 変数 (variable) — 5 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `LocalGet` | 0x20 | 1939 | read_local@161(call:1942) | local_facts(:1941); local_origin が LocalCmp pred の材料 | pure-if whitelist(:44-108) | pattern(:14-31) | read_local(:161-172)→bind_value(:24-33)（mutated local） | local-r | 1 | w2m:44(fib+memory+br_table+call_indirect+host); w2m:167(br_if flush); w2m:576(opt masked/guarded); eval_order:snapshot_local | mutated local は read_local で値 snapshot を let 束縛。fact と local_origin を伝播 |
| `LocalSet` | 0x21 | 1948 | clear_stack_local_refs@1043(call:1953) | local_facts[idx] 更新(:1952); clear_stack_local_refs(:1043) | - | pattern(:14-31) | - | local-w | 2 | w2m:44(fib+memory+br_table+call_indirect+host); w2m:794(local.set/loop); w2m:956(local snapshot); w2m:1370(l_1/l_10); eval_order:snapshot_local | l_idx 代入→fact 更新→stack 上の pred/local_origin を invalidation |
| `LocalTee` | 0x22 | 1955 | clear_stack_local_refs@1043(call:1960);read_local@161(call:1965) | local_facts[idx] 更新(:1959); clear_stack_local_refs(:1043) | RecoverExpr を意図的に落とす(:1961-1964) | pattern(:14-31) | - | local-w | 2 | w2m:1241(tee/global); w2m:702(loop invalidate); eval_order:tee_global,loop_br_if | LocalSet と同じ後、値を push。RecoverExpr は後続の global.set 等で壊れるため落とす |
| `GlobalGet` | 0x23 | 1975 | snapshot_read@148(call:1977) | - | pure-if whitelist(:44-108) | - | Snapshot(Global)(eval_ir:72-81,138-144) | glob-r | 7 | w2m:1241(tee/global); w2m:366(snapshot); eval_order:tee_global | snapshot_read(Global) で eager に let 束縛（参照透明でないため） |
| `GlobalSet` | 0x24 | 1979 | - | - | - | - | - | glob-w | 7 | w2m:1241(tee/global); eval_order:tee_global,trap_before_global_set_and_store | rt.g_idx への代入。先行する trapping 式を flush してから書く |

### テーブル (table) — 8 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `TableGet` | 0x25 | 1984 | snapshot_read@148(call:1989) | - | - | - | Snapshot(Table)(eval_ir:72-81) | tab-r;trap | 7 | w2m:1408(table.get externref) | snapshot_read(Table)。rt.table_get は raw FixedArray index のため OOB は panic |
| `TableSet` | 0x26 | 1991 | - | - | - | - | - | tab-w;trap | 7 | なし（boot の elem 初期化経由のみ） | rt.table_set。OOB は raw index panic（明示 abort ではない） |
| `TableInit` | 0xFC/12 | 2018 | - | - | - | - | - | elem-r;tab-w;trap | 7 | なし（直接テスト無し） | rt.table_init。elem seg を読み、OOB は abort |
| `ElemDrop` | 0xFC/13 | 2025 | - | - | - | - | - | elem-w | 7 | なし（直接テスト無し） | rt.elem_drop（elem_segs[i]=[]） |
| `TableCopy` | 0xFC/14 | 2011 | - | - | - | - | - | tab-r;tab-w;trap | 7 | spec:table_copy_m0-9（多くは imports/linking で skip） | rt.table_copy。OOB は abort |
| `TableGrow` | 0xFC/15 | 1998 | - | - | - | - | - | tab-r;tab-w | 7 | spec:table_grow_m0-5（m6-7 skipped） | rt.table_grow。失敗は -1（trap しない） |
| `TableSize` | 0xFC/16 | 1997 | snapshot_read@148(arm:1997) | - | - | - | Snapshot(TableLength)(eval_ir:72-81) | tab-r | 7 | spec:table_size_m0 | snapshot_read(TableLength)→rt.table_size |
| `TableFill` | 0xFC/17 | 2004 | - | - | - | - | - | tab-w;trap | 7 | なし（直接テスト無し） | rt.table_fill。OOB は "out of bounds table access" abort |

### メモリ (memory) — 29 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `I32Load` | 0x28 | 2028 | emit_mem_load@1259(call:2029) | 結果 fact は Top; BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | pattern(:14-31) | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | w2m:44(fib+memory+br_table+call_indirect+host); w2m:576(opt masked/guarded); w2m:702(loop invalidate); w2m:739(dom BCE); w2m:1064(select eager); spec:memory_m0-4; eval_order:select_oob_before_div0,select_div0_before_oob,snapshot_local,snapshot_load,trap_before_global_set_and_store; hw:zero_page_mem_oob,unaligned_load_store,memory_grow_before_after | emit_mem_load(width=4, I32)。BCE/dom 成立時 *_unchecked。snapshot で eager materialize |
| `I64Load` | 0x29 | 2030 | emit_mem_load@1259(call:2031) | 結果 fact は Top; BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(I64)。BCE/dom 時 *_unchecked。snapshot で eager materialize |
| `F32Load` | 0x2A | 2032 | emit_mem_load@1259(call:2033) | 結果 fact は Top; BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4（float 値の実行検証は薄い） | emit_mem_load(F32,4)。float 値の実行検証は薄い |
| `F64Load` | 0x2B | 2034 | emit_mem_load@1259(call:2035) | 結果 fact は Top; BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4（float 値の実行検証は薄い） | emit_mem_load(F64,8)。float 値の実行検証は薄い |
| `I32Load8S` | 0x2C | 2036 | emit_mem_load@1259(call:2037) | I32Fact::from_s_range(:314); BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(width=1, I32)。BCE/dom 成立時 *_unchecked。snapshot で eager materialize |
| `I32Load8U` | 0x2D | 2045 | emit_mem_load@1259(call:2046) | I32Fact::from_u_range(:300); BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(width=1, I32)。BCE/dom 成立時 *_unchecked。snapshot で eager materialize |
| `I32Load16S` | 0x2E | 2054 | emit_mem_load@1259(call:2055) | I32Fact::from_s_range(:314); BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(width=2, I32)。BCE/dom 成立時 *_unchecked。snapshot で eager materialize |
| `I32Load16U` | 0x2F | 2063 | emit_mem_load@1259(call:2064) | I32Fact::from_u_range(:300); BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(width=2, I32)。BCE/dom 成立時 *_unchecked。snapshot で eager materialize |
| `I64Load8S` | 0x30 | 2072 | emit_mem_load@1259(call:2073) | 結果 fact は Top; BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(I64)。BCE/dom 時 *_unchecked。snapshot で eager materialize |
| `I64Load8U` | 0x31 | 2081 | emit_mem_load@1259(call:2082) | I64Fact::from_u_range(:784); BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(I64)。BCE/dom 時 *_unchecked。snapshot で eager materialize |
| `I64Load16S` | 0x32 | 2090 | emit_mem_load@1259(call:2091) | 結果 fact は Top; BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(I64)。BCE/dom 時 *_unchecked。snapshot で eager materialize |
| `I64Load16U` | 0x33 | 2099 | emit_mem_load@1259(call:2100) | I64Fact::from_u_range(:784); BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(I64)。BCE/dom 時 *_unchecked。snapshot で eager materialize |
| `I64Load32S` | 0x34 | 2108 | emit_mem_load@1259(call:2109) | 結果 fact は Top; BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(I64)。BCE/dom 時 *_unchecked。snapshot で eager materialize |
| `I64Load32U` | 0x35 | 2117 | emit_mem_load@1259(call:2118) | I64Fact::from_u_range(:784); BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | Snapshot(Load)(eval_ir:72-81) | mem-r;trap | 7 | spec:memory_m0-4 | emit_mem_load(I64)。BCE/dom 時 *_unchecked。snapshot で eager materialize |
| `I32Store` | 0x36 | 2128 | emit_mem_store@1297(call:2129) | BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | pattern(:14-31) | - | mem-w;trap | 7 | w2m:739(dom BCE); spec:memory_m0-4; hw:unaligned_load_store,memory_grow_before_after; eval_order:snapshot_load,trap_before_global_set_and_store | emit_mem_store(width=4)。BCE/dom 時 *_unchecked |
| `I64Store` | 0x37 | 2130 | emit_mem_store@1297(call:2131) | BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | mem-w;trap | 7 | spec:memory_m0-4 | emit_mem_store(I64,width=8)。値は to_int() |
| `F32Store` | 0x38 | 2132 | emit_mem_store@1297(call:2133) | BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | mem-w;trap | 7 | spec:memory_m0-4 | emit_mem_store(F32,4) |
| `F64Store` | 0x39 | 2134 | emit_mem_store@1297(call:2135) | BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | mem-w;trap | 7 | spec:memory_m0-4 | emit_mem_store(F64,8) |
| `I32Store8` | 0x3A | 2136 | emit_mem_store@1297(call:2137) | BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | mem-w;trap | 7 | spec:memory_m0-4 | emit_mem_store(width=1)。BCE/dom 時 *_unchecked |
| `I32Store16` | 0x3B | 2138 | emit_mem_store@1297(call:2139) | BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | mem-w;trap | 7 | spec:memory_m0-4 | emit_mem_store(width=2)。BCE/dom 時 *_unchecked |
| `I64Store8` | 0x3C | 2140 | emit_mem_store@1297(call:2141) | BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285); 値は to_int() | - | - | - | mem-w;trap | 7 | spec:memory_m0-4 | emit_mem_store(I64,width=1)。値は to_int() |
| `I64Store16` | 0x3D | 2142 | emit_mem_store@1297(call:2143) | BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285); 値は to_int() | - | - | - | mem-w;trap | 7 | spec:memory_m0-4 | emit_mem_store(I64,width=2)。値は to_int() |
| `I64Store32` | 0x3E | 2144 | emit_mem_store@1297(call:2145) | BCE(:1296,:1309); mem_addr(:1303); record_checked_end(:1285); 値は to_int() | - | - | - | mem-w;trap | 7 | spec:memory_m0-4 | emit_mem_store(I64,width=4)。値は to_int() |
| `MemorySize` | 0x3F | 2146 | snapshot_read@148(arm:2146) | - | - | - | Snapshot(Pages)(eval_ir:72-81) | mem-r | 7 | w2m:197(if/else 多値+signext+bulk); spec:memory_size_m0-3 | snapshot_read(Pages)→rt.mem.size() |
| `MemoryGrow` | 0x40 | 2147 | - | - | - | - | - | mem-w | 7 | w2m:197(if/else 多値+signext+bulk); hw:memory_grow_before_after; spec:memory_grow_m0-5 | rt.mem.grow。失敗は -1（trap しない）。drop は呼び出し側 |
| `MemoryInit` | 0xFC/08 | 2166 | - | - | - | - | - | data-r;mem-w;trap | 7 | なし（spec の data は baseline 未収録） | rt.memory_init（data seg から mem へ。OOB abort） |
| `DataDrop` | 0xFC/09 | 2173 | - | - | - | - | - | data-w | 7 | なし（同上） | rt.data_drop |
| `MemoryCopy` | 0xFC/10 | 2152 | - | - | - | - | - | mem-r;mem-w;trap | 7 | w2m:197(if/else 多値+signext+bulk); w2m:841(rt copy/fill); spec:memory_copy_m0-9 | rt.mem.copy（blit_to、OOB abort） |
| `MemoryFill` | 0xFC/11 | 2159 | - | - | - | - | - | mem-w;trap | 7 | w2m:197(if/else 多値+signext+bulk); w2m:841(rt copy/fill); spec:memory_fill_m0-9 | rt.mem.fill（OOB abort） |

### 定数 (const) — 4 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `I32Const` | 0x41 | 2414 | - | I32Fact::from_const(opt_range:285) | pure-if whitelist(:44-108) | pattern(:14-31) | - | pure | 1 | w2m:44(fib+memory+br_table+call_indirect+host); w2m:138(dce); w2m:167(br_if flush); spec:i32_m0 | I32Fact::from_const を fact に設定し (v) を push |
| `I64Const` | 0x42 | 2422 | - | I64Fact::from_const(opt_range:771) | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:1104(R01-R05); spec:i64_m0 | I64Fact::from_const を fact に設定し (vL) を push |
| `F32Const` | 0x43 | 2430 | - | - | pure-if whitelist(:44-108) | - | - | pure | 6 | なし（直接テスト無し） | ビット保持のため Float::reinterpret_from_int(int_bits) で生成 |
| `F64Const` | 0x44 | 2435 | - | - | pure-if whitelist(:44-108) | - | - | pure | 6 | なし（直接テスト無し） | ビット保持のため Int64 bits→reinterpret_as_double で生成 |

### i32 比較 (cmp-i32) — 11 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `I32Eqz` | 0x45 | 2442 | - | Not(Pred)(:2444-2450) | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:44(fib+memory+br_table+call_indirect+host); w2m:917(b2i/shift); spec:i32_m0 | bool_expr があれば (!b) に変換。pred は Not/local cmp |
| `I32Eq` | 0x46 | 2458 | emit_i32_cmp@3403(arm:2458) | emit_i32_cmp→LocalCmpI32 pred(:3410-3418) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | emit_i32_cmp（unsigned は reinterpret_as_uint）。結果は @rt.b2i で 0/1 |
| `I32Ne` | 0x47 | 2459 | emit_i32_cmp@3403(arm:2459) | emit_i32_cmp→LocalCmpI32 pred(:3410-3418) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | emit_i32_cmp（unsigned は reinterpret_as_uint）。結果は @rt.b2i で 0/1 |
| `I32LtS` | 0x48 | 2460 | emit_i32_cmp@3403(arm:2460) | emit_i32_cmp→LocalCmpI32 pred(:3410-3418) | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:917(b2i/shift); spec:i32_m0 | emit_i32_cmp（unsigned は reinterpret_as_uint）。結果は @rt.b2i で 0/1 |
| `I32LtU` | 0x49 | 2461 | emit_i32_cmp@3403(call:2462) | emit_i32_cmp→LocalCmpI32 pred(:3410-3418) | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:702(loop invalidate); spec:i32_m0 | emit_i32_cmp（unsigned は reinterpret_as_uint）。結果は @rt.b2i で 0/1 |
| `I32GtS` | 0x4A | 2465 | emit_i32_cmp@3403(arm:2465) | emit_i32_cmp→LocalCmpI32 pred(:3410-3418) | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:794(local.set/loop); spec:i32_m0 | emit_i32_cmp（unsigned は reinterpret_as_uint）。結果は @rt.b2i で 0/1 |
| `I32GtU` | 0x4B | 2466 | emit_i32_cmp@3403(call:2467) | emit_i32_cmp→LocalCmpI32 pred(:3410-3418) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | emit_i32_cmp（unsigned は reinterpret_as_uint）。結果は @rt.b2i で 0/1 |
| `I32LeS` | 0x4C | 2470 | emit_i32_cmp@3403(arm:2470) | emit_i32_cmp→LocalCmpI32 pred(:3410-3418) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | emit_i32_cmp（unsigned は reinterpret_as_uint）。結果は @rt.b2i で 0/1 |
| `I32LeU` | 0x4D | 2471 | emit_i32_cmp@3403(call:2472) | emit_i32_cmp→LocalCmpI32 pred(:3410-3418) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | emit_i32_cmp（unsigned は reinterpret_as_uint）。結果は @rt.b2i で 0/1 |
| `I32GeS` | 0x4E | 2475 | emit_i32_cmp@3403(arm:2475) | emit_i32_cmp→LocalCmpI32 pred(:3410-3418) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | emit_i32_cmp（unsigned は reinterpret_as_uint）。結果は @rt.b2i で 0/1 |
| `I32GeU` | 0x4F | 2476 | emit_i32_cmp@3403(call:2477) | emit_i32_cmp→LocalCmpI32 pred(:3410-3418) | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:576(opt masked/guarded); spec:i32_m0 | emit_i32_cmp（unsigned は reinterpret_as_uint）。結果は @rt.b2i で 0/1 |

### i64 比較 (cmp-i64) — 11 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `I64Eqz` | 0x50 | 2480 | - | LocalCmpI64 pred(:2482-2484) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | a == 0L。local_origin から LocalCmpI64 pred |
| `I64Eq` | 0x51 | 2488 | emit_i64_cmp@3423(arm:2488) | emit_i64_cmp→LocalCmpI64 pred(:3430-3438) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0; eval_order:extension_boundaries | emit_i64_cmp（unsigned は reinterpret_as_uint64）。結果は @rt.b2i |
| `I64Ne` | 0x52 | 2489 | emit_i64_cmp@3423(arm:2489) | emit_i64_cmp→LocalCmpI64 pred(:3430-3438) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | emit_i64_cmp（unsigned は reinterpret_as_uint64）。結果は @rt.b2i |
| `I64LtS` | 0x53 | 2490 | emit_i64_cmp@3423(arm:2490) | emit_i64_cmp→LocalCmpI64 pred(:3430-3438) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | emit_i64_cmp（unsigned は reinterpret_as_uint64）。結果は @rt.b2i |
| `I64LtU` | 0x54 | 2491 | emit_i64_cmp@3423(call:2492) | emit_i64_cmp→LocalCmpI64 pred(:3430-3438) | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:197(if/else 多値+signext+bulk); spec:i64_m0 | emit_i64_cmp（unsigned は reinterpret_as_uint64）。結果は @rt.b2i |
| `I64GtS` | 0x55 | 2495 | emit_i64_cmp@3423(arm:2495) | emit_i64_cmp→LocalCmpI64 pred(:3430-3438) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | emit_i64_cmp（unsigned は reinterpret_as_uint64）。結果は @rt.b2i |
| `I64GtU` | 0x56 | 2496 | emit_i64_cmp@3423(call:2497) | emit_i64_cmp→LocalCmpI64 pred(:3430-3438) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | emit_i64_cmp（unsigned は reinterpret_as_uint64）。結果は @rt.b2i |
| `I64LeS` | 0x57 | 2500 | emit_i64_cmp@3423(arm:2500) | emit_i64_cmp→LocalCmpI64 pred(:3430-3438) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | emit_i64_cmp（unsigned は reinterpret_as_uint64）。結果は @rt.b2i |
| `I64LeU` | 0x58 | 2501 | emit_i64_cmp@3423(call:2502) | emit_i64_cmp→LocalCmpI64 pred(:3430-3438) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | emit_i64_cmp（unsigned は reinterpret_as_uint64）。結果は @rt.b2i |
| `I64GeS` | 0x59 | 2505 | emit_i64_cmp@3423(arm:2505) | emit_i64_cmp→LocalCmpI64 pred(:3430-3438) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | emit_i64_cmp（unsigned は reinterpret_as_uint64）。結果は @rt.b2i |
| `I64GeU` | 0x5A | 2506 | emit_i64_cmp@3423(call:2507) | emit_i64_cmp→LocalCmpI64 pred(:3430-3438) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | emit_i64_cmp（unsigned は reinterpret_as_uint64）。結果は @rt.b2i |

### f32 比較 (cmp-f32) — 6 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `F32Eq` | 0x5B | 2510 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |
| `F32Ne` | 0x5C | 2519 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |
| `F32Lt` | 0x5D | 2528 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |
| `F32Gt` | 0x5E | 2537 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |
| `F32Le` | 0x5F | 2546 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |
| `F32Ge` | 0x60 | 2555 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |

### f64 比較 (cmp-f64) — 6 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `F64Eq` | 0x61 | 2510 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |
| `F64Ne` | 0x62 | 2519 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |
| `F64Lt` | 0x63 | 2528 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |
| `F64Gt` | 0x64 | 2537 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |
| `F64Le` | 0x65 | 2546 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |
| `F64Ge` | 0x66 | 2555 | - | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | F32/F64 は同一 match 腕（F32Eq\|F64Eq 等）。b2i。NaN は比較結果 false（!= は true） |

### i32 数値 (num-i32) — 18 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `I32Clz` | 0x67 | 2566 | emit_un_fact@3355(call:2567) | I32Fact::from_u_range(0,32)(:300) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | @rt.i32_clz; fact は [0,32] |
| `I32Ctz` | 0x68 | 2570 | emit_un_fact@3355(call:2571) | I32Fact::from_u_range(0,32)(:300) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | @rt.i32_ctz; fact は [0,32] |
| `I32Popcnt` | 0x69 | 2574 | emit_un_fact@3355(call:2575) | I32Fact::from_u_range(0,32)(:300) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | @rt.i32_popcnt; fact は [0,32] |
| `I32Add` | 0x6A | 2578 | emit_bin_fact@3384(call:2579) | I32Fact::add(:355) | pure-if whitelist(:44-108) | pattern(:14-31) | - | pure | 1 | w2m:44(fib+memory+br_table+call_indirect+host); w2m:167(br_if flush); w2m:576(opt masked/guarded); spec:i32_m0 | (a + b) インライン; I32Fact::add で fact 更新 |
| `I32Sub` | 0x6B | 2582 | emit_bin_fact@3384(call:2583) | I32Fact::sub(:406) | pure-if whitelist(:44-108) | pattern(:14-31) | - | pure | 4 | w2m:44(fib+memory+br_table+call_indirect+host); spec:i32_m0; eval_order:snapshot_local,snapshot_load,br_if_fallthrough | (a - b) インライン; I32Fact::sub で fact 更新 |
| `I32Mul` | 0x6C | 2586 | emit_bin_fact@3384(call:2587) | I32Fact::mul(:438) | pure-if whitelist(:44-108) | pattern(:14-31) | - | pure | 1 | w2m:1104(R01-R05); w2m:1280(trap ValFact); spec:i32_m0 | (a * b) インライン; I32Fact::mul で fact 更新 |
| `I32DivS` | 0x6D | 2590 | - | can_elide_i32_div_s(:1329) | - | - | bind_value(:24-33)（may_trap 時） | pure;trap | 4 | w2m:406(spec_compliance); w2m:639(div/atomic elision); w2m:1280(trap ValFact); spec:i32_m0; eval_order:xor_select_trap,shift_select_trap,select_oob_before_div0,select_div0_before_oob,trap_before_global_set_and_store,if_unselected_branch_trap; hw:xor_select_trap,shift_select_trap,select_oob_before_div0,select_div0_before_oob,trap_before_side_effects,if_unselected_branch_trap | can_elide 時は (a/b)、それ以外は @rt.i32_div_s（0除算/INT_MIN÷-1 trap） |
| `I32DivU` | 0x6E | 2608 | - | can_elide_i32_div_u(:1334); I32Fact::div_u(:603) | - | - | bind_value(:24-33)（may_trap 時） | pure;trap | 4 | w2m:639(div/atomic elision); spec:i32_m0 | @rt.i32_div_u。can_elide 時は unsigned 除算に置換 |
| `I32RemS` | 0x6F | 2629 | - | can_elide_i32_div_s(:1329) | - | - | bind_value(:24-33)（may_trap 時） | pure;trap | 4 | spec:i32_m0 | @rt.i32_rem_s。can_elide 時は % |
| `I32RemU` | 0x70 | 2647 | - | can_elide_i32_div_u(:1334); I32Fact::rem_u(:612) | - | - | bind_value(:24-33)（may_trap 時） | pure;trap | 4 | spec:i32_m0 | @rt.i32_rem_u。can_elide 時は unsigned % |
| `I32And` | 0x71 | 2668 | emit_bin_fact@3384(call:2669) | I32Fact::bit_and(:471) | pure-if whitelist(:44-108) | pattern(:14-31) | - | pure | 4 | w2m:576(opt masked/guarded); w2m:873(i64 wrap alignment); w2m:1104(R01-R05); spec:i32_m0 | (a & b) インライン; I32Fact::bit_and で fact 更新 |
| `I32Or` | 0x72 | 2672 | emit_bin_fact@3384(call:2673) | I32Fact::bit_or(:492) | pure-if whitelist(:44-108) | pattern(:14-31) | - | pure | 4 | w2m:639(div/atomic elision); spec:i32_m0 | (a \| b) インライン; I32Fact::bit_or で fact 更新 |
| `I32Xor` | 0x73 | 2676 | recover_not@3637(call:2684) | I32Fact::bit_xor(:513) | R03 recover_not(emitter:3637); pure-if whitelist(:44-108) | pattern(:14-31) | - | pure | 4 | w2m:1104(R01-R05); w2m:1280(trap ValFact); spec:i32_m0; eval_order:xor_select_trap,xor_complement; hw:xor_select_trap,r01_r05_pos_neg | R03: 片側 -1 のとき recover_not。それ以外は (a^b) |
| `I32Shl` | 0x74 | 2701 | - | I32Fact::shl(:533); 定数シフト量はインライン化 | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:917(b2i/shift); w2m:1280(trap ValFact); spec:i32_m0 | 定数シフトは (a << k) にインライン化（k&31、0 は恒等）。trap は operand 伝播のみ |
| `I32ShrS` | 0x75 | 2730 | - | I32Fact::shr_s(:590) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | 定数シフトは (a >> k)。符号付き右シフト |
| `I32ShrU` | 0x76 | 2759 | - | I32Fact::shr_u(:566) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | 定数シフトは unsigned シフトに置換 |
| `I32Rotl` | 0x77 | 2798 | emit_bin@3373(arm:2798) | - | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | @rt.i32_rotl。fact 更新なし |
| `I32Rotr` | 0x78 | 2799 | emit_bin@3373(arm:2799) | - | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i32_m0 | @rt.i32_rotr。fact 更新なし |

### i64 数値 (num-i64) — 18 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `I64Clz` | 0x79 | 2802 | - | I64Fact::from_u_range(0,64)(:784) | RecoverExpr::I64Clz(recover_expr:8) 生成; R01; pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:1104(R01-R05); spec:i64_m0; eval_order:count64_wrap | @rt.i64_clz; RecoverExpr::I64Clz 生成（R01）; fact は [0,64] |
| `I64Ctz` | 0x7A | 2818 | - | I64Fact::from_u_range(0,64)(:784) | RecoverExpr::I64Ctz(recover_expr:9) 生成; R01; pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:1104(R01-R05); spec:i64_m0; eval_order:count64_wrap | @rt.i64_ctz; RecoverExpr::I64Ctz 生成（R01）; fact は [0,64] |
| `I64Popcnt` | 0x7B | 2834 | - | I64Fact::from_u_range(0,64)(:784) | RecoverExpr::I64Popcnt(recover_expr:10) 生成; R01; pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:1104(R01-R05); spec:i64_m0; eval_order:count64_wrap | @rt.i64_popcnt; RecoverExpr::I64Popcnt 生成（R01）; fact は [0,64] |
| `I64Add` | 0x7C | 2850 | emit_bin_fact@3384(call:2851) | I64Fact::add(:831) | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:873(i64 wrap alignment); w2m:1104(R01-R05); spec:i64_m0 | (a + b) インライン; I64Fact::add で fact 更新 |
| `I64Sub` | 0x7D | 2854 | emit_bin_fact@3384(call:2855) | I64Fact::sub(:857) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | (a - b) インライン; I64Fact::sub で fact 更新 |
| `I64Mul` | 0x7E | 2858 | emit_bin_fact@3384(call:2859) | I64Fact::mul(:883) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | (a * b) インライン; I64Fact::mul で fact 更新 |
| `I64DivS` | 0x7F | 2862 | - | can_elide_i64_div_s(:1339) | - | - | bind_value(:24-33)（may_trap 時） | pure;trap | 4 | spec:i64_m0 | @rt.i64_div_s（INT64_MIN÷-1/0除算 trap）。can_elide 時は (a/b) |
| `I64DivU` | 0x80 | 2880 | - | can_elide_i64_div_u(:1344); I64Fact::div_u(:1044) | - | - | bind_value(:24-33)（may_trap 時） | pure;trap | 4 | spec:i64_m0 | @rt.i64_div_u。can_elide 時は unsigned 除算 |
| `I64RemS` | 0x81 | 2901 | - | can_elide_i64_div_s(:1339) | - | - | bind_value(:24-33)（may_trap 時） | pure;trap | 4 | spec:i64_m0 | @rt.i64_rem_s。can_elide 時は % |
| `I64RemU` | 0x82 | 2919 | - | can_elide_i64_div_u(:1344); I64Fact::rem_u(:1059) | - | - | bind_value(:24-33)（may_trap 時） | pure;trap | 4 | spec:i64_m0 | @rt.i64_rem_u。can_elide 時は unsigned % |
| `I64And` | 0x83 | 2940 | emit_bin_fact@3384(call:2941) | I64Fact::bit_and(:907) | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:873(i64 wrap alignment); w2m:1104(R01-R05); spec:i64_m0 | (a & b) インライン; I64Fact::bit_and で fact 更新 |
| `I64Or` | 0x84 | 2944 | emit_bin_fact@3384(call:2945) | I64Fact::bit_or(:926) | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | (a \| b) インライン; I64Fact::bit_or で fact 更新 |
| `I64Xor` | 0x85 | 2948 | recover_not@3637(call:2956) | I64Fact::bit_xor(:944) | R03 recover_not(emitter:3637); pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:1104(R01-R05); spec:i64_m0; eval_order:xor_complement | R03: 片側 -1L のとき recover_not |
| `I64Shl` | 0x86 | 2973 | - | I64Fact::shl(:962); R04/定数シフト | R04 消費（I64ExtendI32S/U のシフト量）; pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:1104(R01-R05); spec:i64_m0; eval_order:normal_const_xor_shift_ext_wrap; hw:r01_r05_pos_neg | 定数シフト/R04（extend_i32 のシフト量）最適化。trap は operand 伝播のみ |
| `I64ShrS` | 0x87 | 3019 | - | I64Fact::shr_s(:1026); R04/定数シフト | R04 消費（I64ExtendI32S/U のシフト量）; pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | 定数シフト/R04 最適化 |
| `I64ShrU` | 0x88 | 3065 | - | I64Fact::shr_u(:993); R04/定数シフト | R04 消費（I64ExtendI32S/U のシフト量）; pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:1104(R01-R05); spec:i64_m0 | 定数シフト/R04 最適化 |
| `I64Rotl` | 0x89 | 3128 | emit_bin@3373(arm:3128) | - | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | @rt.i64_rotl。fact 更新なし |
| `I64Rotr` | 0x8A | 3129 | emit_bin@3373(arm:3129) | - | pure-if whitelist(:44-108) | - | - | pure | 4 | spec:i64_m0 | @rt.i64_rotr。fact 更新なし |

### f32 数値 (num-f32) — 14 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `F32Abs` | 0x8B | 3132 | emit_un@3335(arm:3132) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | @rt.f32_abs（符号ビットのみ操作） |
| `F32Neg` | 0x8C | 3133 | emit_un@3335(arm:3133) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | @rt.f32_neg（符号ビット反転） |
| `F32Ceil` | 0x8D | 3134 | emit_un@3335(call:3135) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | float 演算。NaN/±0/丸めは rt 実装依存。fact なし |
| `F32Floor` | 0x8E | 3138 | emit_un@3335(call:3139) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | float 演算。NaN/±0/丸めは rt 実装依存。fact なし |
| `F32Trunc` | 0x8F | 3142 | emit_un@3335(call:3143) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | float 演算。NaN/±0/丸めは rt 実装依存。fact なし |
| `F32Nearest` | 0x90 | 3146 | emit_un@3335(arm:3146) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | float 演算。NaN/±0/丸めは rt 実装依存。fact なし |
| `F32Sqrt` | 0x91 | 3147 | emit_un@3335(arm:3147) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | a.sqrt() |
| `F32Add` | 0x92 | 3148 | emit_bin@3373(arm:3148) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | (a + b) |
| `F32Sub` | 0x93 | 3149 | emit_bin@3373(arm:3149) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | (a - b) |
| `F32Mul` | 0x94 | 3150 | emit_bin@3373(arm:3150) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | (a * b) |
| `F32Div` | 0x95 | 3151 | emit_bin@3373(arm:3151) | - | - | - | bind_value(:24-33)（may_trap 時） | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | (a / b)（0除算は inf/NaN、trap しない） |
| `F32Min` | 0x96 | 3152 | emit_bin@3373(arm:3152) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | @rt.f32_min（NaN/±0 の仕様規則は rt 実装依存） |
| `F32Max` | 0x97 | 3153 | emit_bin@3373(arm:3153) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | @rt.f32_max（NaN/±0） |
| `F32Copysign` | 0x98 | 3154 | emit_bin@3373(call:3155) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | @rt.f32_copysign |

### f64 数値 (num-f64) — 14 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `F64Abs` | 0x99 | 3158 | emit_un@3335(arm:3158) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | @rt.f64_abs |
| `F64Neg` | 0x9A | 3159 | emit_un@3335(arm:3159) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | @rt.f64_neg |
| `F64Ceil` | 0x9B | 3160 | emit_un@3335(arm:3160) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | float 演算。NaN/±0/丸めは rt 実装依存。fact なし |
| `F64Floor` | 0x9C | 3161 | emit_un@3335(arm:3161) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | float 演算。NaN/±0/丸めは rt 実装依存。fact なし |
| `F64Trunc` | 0x9D | 3162 | emit_un@3335(arm:3162) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | float 演算。NaN/±0/丸めは rt 実装依存。fact なし |
| `F64Nearest` | 0x9E | 3163 | emit_un@3335(arm:3163) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | float 演算。NaN/±0/丸めは rt 実装依存。fact なし |
| `F64Sqrt` | 0x9F | 3164 | emit_un@3335(arm:3164) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | a.sqrt() |
| `F64Add` | 0xA0 | 3165 | emit_bin@3373(arm:3165) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | (a + b) |
| `F64Sub` | 0xA1 | 3166 | emit_bin@3373(arm:3166) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | (a - b) |
| `F64Mul` | 0xA2 | 3167 | emit_bin@3373(arm:3167) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | (a * b) |
| `F64Div` | 0xA3 | 3168 | emit_bin@3373(arm:3168) | - | - | - | bind_value(:24-33)（may_trap 時） | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | (a / b) |
| `F64Min` | 0xA4 | 3169 | emit_bin@3373(arm:3169) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | @rt.f64_min |
| `F64Max` | 0xA5 | 3170 | emit_bin@3373(arm:3170) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | @rt.f64_max |
| `F64Copysign` | 0xA6 | 3171 | emit_bin@3373(call:3172) | - | - | - | - | pure;nan | 6 | なし（float の spec モジュール未収録・単体も無し） | @rt.f64_copysign |

### 変換 (conv) — 25 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `I32WrapI64` | 0xA7 | 3175 | recover_count@3620(call:3182);reuse_operand@695(call:3196) | I32Fact::wrap_i64(:1107); R01/R02/R04/R05 | RecoverExpr::I32WrapI64(recover_expr:13) 生成; R01/R02 消費; R04/R05 の前提; pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:1104(R01-R05); w2m:1241(tee/global); w2m:873(i64 wrap alignment); eval_order:count64_wrap,extension_boundaries,normal_const_xor_shift_ext_wrap; hw:r01_r05_pos_neg | R01（count64）/R02（extend→wrap）を消費。それ以外は a.to_int() + RecoverExpr::I32WrapI64 を保存 |
| `I32TruncF32S` | 0xA8 | 3216 | emit_un_trapping@3345(call:3217) | - | - | - | bind_value(:24-33)（may_trap 時） | pure;trap;nan | 6 | spec:conversions_m0 | @rt.i32_trunc_f64_s（f32→f64 経由）。NaN/範囲外で trap |
| `I32TruncF32U` | 0xA9 | 3220 | emit_un_trapping@3345(call:3221) | - | - | - | bind_value(:24-33)（may_trap 時） | pure;trap;nan | 6 | spec:conversions_m0 | @rt.i32_trunc_f64_u。NaN/範囲外で trap |
| `I32TruncF64S` | 0xAA | 3224 | emit_un_trapping@3345(call:3225) | - | - | - | bind_value(:24-33)（may_trap 時） | pure;trap;nan | 6 | spec:conversions_m0 | @rt.i32_trunc_f64_s。NaN/範囲外で trap |
| `I32TruncF64U` | 0xAB | 3226 | emit_un_trapping@3345(call:3227) | - | - | - | bind_value(:24-33)（may_trap 時） | pure;trap;nan | 6 | spec:conversions_m0 | @rt.i32_trunc_f64_u。NaN/範囲外で trap |
| `I64ExtendI32S` | 0xAC | 3228 | - | I64Fact::extend_i32_s(:1089); R02 | RecoverExpr::I64ExtendI32S(recover_expr:11) 生成; R02; pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:1104(R01-R05); eval_order:extension_boundaries | R02 用 RecoverExpr を保存。a.to_int64() |
| `I64ExtendI32U` | 0xAD | 3244 | reuse_operand@695(call:3253) | I64Fact::extend_i32_u(:1075); R05(:20) | RecoverExpr::I64ExtendI32U(recover_expr:12) 生成; R05(:20); pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:1104(R01-R05); w2m:1241(tee/global); w2m:873(i64 wrap alignment); eval_order:extension_boundaries,normal_const_xor_shift_ext_wrap | R05 判定（upper32 zero）。成立時は元オペランド再利用、不成立は unsigned 変換 |
| `I64TruncF32S` | 0xAE | 3276 | emit_un_trapping@3345(call:3277) | - | - | - | bind_value(:24-33)（may_trap 時） | pure;trap;nan | 6 | spec:conversions_m0 | @rt.i64_trunc_f64_s（f32→f64）。NaN/範囲外で trap |
| `I64TruncF32U` | 0xAF | 3280 | emit_un_trapping@3345(call:3281) | - | - | - | bind_value(:24-33)（may_trap 時） | pure;trap;nan | 6 | spec:conversions_m0 | @rt.i64_trunc_f64_u。NaN/範囲外で trap |
| `I64TruncF64S` | 0xB0 | 3284 | emit_un_trapping@3345(call:3285) | - | - | - | bind_value(:24-33)（may_trap 時） | pure;trap;nan | 6 | spec:conversions_m0 | @rt.i64_trunc_f64_s。NaN/範囲外で trap |
| `I64TruncF64U` | 0xB1 | 3286 | emit_un_trapping@3345(call:3287) | - | - | - | bind_value(:24-33)（may_trap 時） | pure;trap;nan | 6 | spec:conversions_m0 | @rt.i64_trunc_f64_u。NaN/範囲外で trap |
| `F32ConvertI32S` | 0xB2 | 3288 | emit_un@3335(arm:3288) | - | - | - | - | pure | 6 | spec:conversions_m0 | Float::from_int（丸め nearest-even） |
| `F32ConvertI32U` | 0xB3 | 3289 | emit_un@3335(arm:3289) | - | - | - | - | pure | 6 | spec:conversions_m0 | @rt.f32_convert_i32_u |
| `F32ConvertI64S` | 0xB4 | 3290 | emit_un@3335(arm:3290) | - | - | - | - | pure | 6 | w2m:406(spec_compliance); spec:conversions_m0 | @rt.f32_convert_i64_s |
| `F32ConvertI64U` | 0xB5 | 3291 | emit_un@3335(arm:3291) | - | - | - | - | pure | 6 | spec:conversions_m0 | @rt.f32_convert_i64_u |
| `F32DemoteF64` | 0xB6 | 3292 | emit_un@3335(arm:3292) | - | - | - | - | pure;nan | 6 | spec:conversions_m0 | Float::from_double。NaN payload/符号に注意 |
| `F64ConvertI32S` | 0xB7 | 3293 | emit_un@3335(arm:3293) | - | - | - | - | pure | 6 | spec:conversions_m0 | a.to_double() |
| `F64ConvertI32U` | 0xB8 | 3294 | emit_un@3335(arm:3294) | - | - | - | - | pure | 6 | spec:conversions_m0 | @rt.f64_convert_i32_u |
| `F64ConvertI64S` | 0xB9 | 3295 | emit_un@3335(arm:3295) | - | - | - | - | pure | 6 | spec:conversions_m0 | a.to_double() |
| `F64ConvertI64U` | 0xBA | 3296 | emit_un@3335(arm:3296) | - | - | - | - | pure | 6 | spec:conversions_m0 | @rt.f64_convert_i64_u |
| `F64PromoteF32` | 0xBB | 3297 | emit_un@3335(arm:3297) | - | - | - | - | pure;nan | 6 | spec:conversions_m0 | a.to_double() |
| `I32ReinterpretF32` | 0xBC | 3298 | emit_un@3335(call:3299) | - | - | - | - | pure | 6 | spec:conversions_m0 | ビット再解釈（reinterpret_as_int） |
| `I64ReinterpretF64` | 0xBD | 3300 | emit_un@3335(call:3301) | - | - | - | - | pure | 6 | spec:conversions_m0 | ビット再解釈（reinterpret_as_int64） |
| `F32ReinterpretI32` | 0xBE | 3302 | emit_un@3335(call:3303) | - | - | - | - | pure | 6 | spec:conversions_m0 | ビット再解釈（Float::reinterpret_from_int） |
| `F64ReinterpretI64` | 0xBF | 3304 | emit_un@3335(call:3305) | - | - | - | - | pure | 6 | spec:conversions_m0 | ビット再解釈（reinterpret_as_double） |

### 符号拡張 (signext) — 5 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `I32Extend8S` | 0xC0 | 3308 | emit_un@3335(arm:3308) | - | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:197(if/else 多値+signext+bulk); spec:i32_m0 | ((a << 24) >> 24) にインライン化。fact は Top のまま |
| `I32Extend16S` | 0xC1 | 3309 | emit_un@3335(arm:3309) | - | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:197(if/else 多値+signext+bulk); spec:i32_m0 | ((a << 16) >> 16) |
| `I64Extend8S` | 0xC2 | 3310 | emit_un@3335(arm:3310) | - | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:197(if/else 多値+signext+bulk); spec:i64_m0 | ((a << 56) >> 56) |
| `I64Extend16S` | 0xC3 | 3311 | emit_un@3335(arm:3311) | - | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:197(if/else 多値+signext+bulk); spec:i64_m0 | ((a << 48) >> 48) |
| `I64Extend32S` | 0xC4 | 3312 | emit_un@3335(arm:3312) | - | pure-if whitelist(:44-108) | - | - | pure | 4 | w2m:197(if/else 多値+signext+bulk); spec:i64_m0 | ((a << 32) >> 32) |

### 飽和変換 (trunc-sat) — 8 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `I32TruncSatF32S` | 0xFC/00 | 3315 | emit_un@3335(call:3316) | - | - | - | - | pure;nan | 6 | spec:conversions_m0 | 飽和変換。NaN→0、±inf→min/max、trap なし。fact なし |
| `I32TruncSatF32U` | 0xFC/01 | 3317 | emit_un@3335(call:3318) | - | - | - | - | pure;nan | 6 | spec:conversions_m0 | 飽和変換。NaN→0、±inf→min/max、trap なし。fact なし |
| `I32TruncSatF64S` | 0xFC/02 | 3319 | emit_un@3335(call:3320) | - | - | - | - | pure;nan | 6 | spec:conversions_m0 | 飽和変換。NaN→0、±inf→min/max、trap なし。fact なし |
| `I32TruncSatF64U` | 0xFC/03 | 3321 | emit_un@3335(call:3322) | - | - | - | - | pure;nan | 6 | spec:conversions_m0 | 飽和変換。NaN→0、±inf→min/max、trap なし。fact なし |
| `I64TruncSatF32S` | 0xFC/04 | 3323 | emit_un@3335(call:3324) | - | - | - | - | pure;nan | 6 | spec:conversions_m0 | 飽和変換。NaN→0、±inf→min/max、trap なし。fact なし |
| `I64TruncSatF32U` | 0xFC/05 | 3325 | emit_un@3335(call:3326) | - | - | - | - | pure;nan | 6 | spec:conversions_m0 | 飽和変換。NaN→0、±inf→min/max、trap なし。fact なし |
| `I64TruncSatF64S` | 0xFC/06 | 3327 | emit_un@3335(call:3328) | - | - | - | - | pure;nan | 6 | spec:conversions_m0 | 飽和変換。NaN→0、±inf→min/max、trap なし。fact なし |
| `I64TruncSatF64U` | 0xFC/07 | 3329 | emit_un@3335(call:3330) | - | - | - | - | pure;nan | 6 | spec:conversions_m0 | 飽和変換。NaN→0、±inf→min/max、trap なし。fact なし |

### atomic (0xFE) (atomic) — 67 件

| variant | opcode | emit_arm | helpers | opt_range | recover_expr | loop_store | eval_ir | effects | phase | tests | notes |
|---|---|---:|---|---|---|---|---|---|---|---:|---|---|
| `MemoryAtomicNotify` | 0xFE/00 | 2176 | emit_addr_opt@1218(call:2180) | eff_addr_fact(:1349) 経由の mem_addr 簡約のみ | - | - | - | sync;mem-r;reenter;trap | 8 | w2m:451(atomics) | rt.mem.atomic_notify(addr,cnt)。整列検査+load のみ、戻り値 0 固定・実通知なし |
| `MemoryAtomicWait32` | 0xFE/01 | 2183 | emit_addr_opt@1218(call:2188) | eff_addr_fact(:1349) 経由の mem_addr 簡約のみ | - | - | - | sync;mem-r;reenter;trap | 8 | w2m:451(atomics) | rt.mem.atomic_wait32。整列検査+load 比較のみでブロックしない（1/2 を返す） |
| `MemoryAtomicWait64` | 0xFE/02 | 2194 | emit_addr_opt@1218(call:2199) | eff_addr_fact(:1349) 経由の mem_addr 簡約のみ | - | - | - | sync;mem-r;reenter;trap | 8 | w2m:451(atomics) | rt.mem.atomic_wait64。同上（i64 比較） |
| `AtomicFence` | 0xFE/03 | 2205 | - | - | - | - | - | sync | 8 | w2m:451(atomics) | rt.mem.atomic_fence。現行実装は no-op |
| `I32AtomicLoad` | 0xFE/10 | 2209 | emit_atomic_load_opt@1332(call:2210) | atomic align elide(is_aligned:337); BCE/dom(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | sync;mem-r;trap | 8 | w2m:451(atomics); w2m:639(div/atomic elision); w2m:873(i64 wrap alignment) | 整列証明時は通常 load_i32（atomicity を落とす）。それ以外は atomic_load_i32 |
| `I64AtomicLoad` | 0xFE/11 | 2220 | emit_atomic_load_opt@1332(call:2221) | atomic align elide(is_aligned:337); BCE/dom(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | sync;mem-r;trap | 8 | w2m:451(atomics); w2m:873(i64 wrap alignment) | 整列証明時は通常 load_i64。それ以外は atomic_load_i64 |
| `I32AtomicLoad8U` | 0xFE/12 | 2231 | emit_atomic_load_opt@1332(call:2232) | atomic align elide(is_aligned:337); BCE/dom(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | sync;mem-r;trap | 8 | なし | 1byte は整列検査なし（atomic_load_i8_u は通常 load） |
| `I32AtomicLoad16U` | 0xFE/13 | 2242 | emit_atomic_load_opt@1332(call:2243) | atomic align elide(is_aligned:337); BCE/dom(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | sync;mem-r;trap | 8 | なし | 2byte は align mask 1。証明時は通常 load_i16_u |
| `I64AtomicLoad8U` | 0xFE/14 | 2253 | emit_atomic_load_opt@1332(call:2254) | atomic align elide(is_aligned:337); BCE/dom(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | sync;mem-r;trap | 8 | なし | 1byte は整列検査なし |
| `I64AtomicLoad16U` | 0xFE/15 | 2264 | emit_atomic_load_opt@1332(call:2265) | atomic align elide(is_aligned:337); BCE/dom(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | sync;mem-r;trap | 8 | なし | 2byte は align mask 1 |
| `I64AtomicLoad32U` | 0xFE/16 | 2275 | emit_atomic_load_opt@1332(call:2276) | atomic align elide(is_aligned:337); BCE/dom(:1296,:1309); mem_addr(:1303); record_checked_end(:1285) | - | - | - | sync;mem-r;trap | 8 | なし | 4byte は align mask 3 |
| `I32AtomicStore` | 0xFE/17 | 2286 | emit_atomic_store_opt@1375(call:2287) | atomic align elide(:337); BCE/dom(:1296,:1309); mem_addr(:1303) | - | - | - | sync;mem-w;trap | 8 | w2m:451(atomics) | 整列証明時は通常 store_i32。それ以外は atomic_store_i32 |
| `I64AtomicStore` | 0xFE/18 | 2290 | emit_atomic_store_opt@1375(call:2291) | atomic align elide(:337); BCE/dom(:1296,:1309); mem_addr(:1303) | - | - | - | sync;mem-w;trap | 8 | w2m:451(atomics) | 整列証明時は通常 store_i64 |
| `I32AtomicStore8` | 0xFE/19 | 2294 | emit_atomic_store_opt@1375(call:2295) | atomic align elide(:337); BCE/dom(:1296,:1309); mem_addr(:1303) | - | - | - | sync;mem-w;trap | 8 | なし | 1byte は整列検査なし |
| `I32AtomicStore16` | 0xFE/1A | 2298 | emit_atomic_store_opt@1375(call:2299) | atomic align elide(:337); BCE/dom(:1296,:1309); mem_addr(:1303) | - | - | - | sync;mem-w;trap | 8 | なし | 2byte は align mask 1 |
| `I64AtomicStore8` | 0xFE/1B | 2302 | emit_atomic_store_opt@1375(call:2303) | atomic align elide(:337); BCE/dom(:1296,:1309); mem_addr(:1303) | - | - | - | sync;mem-w;trap | 8 | なし | 1byte、値は to_int() |
| `I64AtomicStore16` | 0xFE/1C | 2306 | emit_atomic_store_opt@1375(call:2307) | atomic align elide(:337); BCE/dom(:1296,:1309); mem_addr(:1303) | - | - | - | sync;mem-w;trap | 8 | なし | 2byte、値は to_int() |
| `I64AtomicStore32` | 0xFE/1D | 2310 | emit_atomic_store_opt@1375(call:2311) | atomic align elide(:337); BCE/dom(:1296,:1309); mem_addr(:1303) | - | - | - | sync;mem-w;trap | 8 | なし | 4byte、値は to_int() |
| `I32AtomicRmwAdd` | 0xFE/1E | 2314 | emit_atomic_rmw@1480(call:2315) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | w2m:451(atomics) | rt.mem.atomic_rmw_add_i32（load+add+store の非同期安全でない実装） |
| `I64AtomicRmwAdd` | 0xFE/1F | 2316 | emit_atomic_rmw@1480(call:2317) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | rt.mem.atomic_rmw_add_i64 |
| `I32AtomicRmw8AddU` | 0xFE/20 | 2318 | emit_atomic_rmw@1480(call:2319) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw16AddU` | 0xFE/21 | 2320 | emit_atomic_rmw@1480(call:2321) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw8AddU` | 0xFE/22 | 2322 | emit_atomic_rmw@1480(call:2323) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw16AddU` | 0xFE/23 | 2324 | emit_atomic_rmw@1480(call:2325) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw32AddU` | 0xFE/24 | 2326 | emit_atomic_rmw@1480(call:2327) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmwSub` | 0xFE/25 | 2328 | emit_atomic_rmw@1480(call:2329) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmwSub` | 0xFE/26 | 2330 | emit_atomic_rmw@1480(call:2331) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw8SubU` | 0xFE/27 | 2332 | emit_atomic_rmw@1480(call:2333) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw16SubU` | 0xFE/28 | 2334 | emit_atomic_rmw@1480(call:2335) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw8SubU` | 0xFE/29 | 2336 | emit_atomic_rmw@1480(call:2337) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw16SubU` | 0xFE/2A | 2338 | emit_atomic_rmw@1480(call:2339) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw32SubU` | 0xFE/2B | 2340 | emit_atomic_rmw@1480(call:2341) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmwAnd` | 0xFE/2C | 2342 | emit_atomic_rmw@1480(call:2343) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmwAnd` | 0xFE/2D | 2344 | emit_atomic_rmw@1480(call:2345) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw8AndU` | 0xFE/2E | 2346 | emit_atomic_rmw@1480(call:2347) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw16AndU` | 0xFE/2F | 2348 | emit_atomic_rmw@1480(call:2349) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw8AndU` | 0xFE/30 | 2350 | emit_atomic_rmw@1480(call:2351) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw16AndU` | 0xFE/31 | 2352 | emit_atomic_rmw@1480(call:2353) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw32AndU` | 0xFE/32 | 2354 | emit_atomic_rmw@1480(call:2355) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmwOr` | 0xFE/33 | 2356 | emit_atomic_rmw@1480(call:2357) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmwOr` | 0xFE/34 | 2358 | emit_atomic_rmw@1480(call:2359) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw8OrU` | 0xFE/35 | 2360 | emit_atomic_rmw@1480(call:2361) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw16OrU` | 0xFE/36 | 2362 | emit_atomic_rmw@1480(call:2363) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw8OrU` | 0xFE/37 | 2364 | emit_atomic_rmw@1480(call:2365) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw16OrU` | 0xFE/38 | 2366 | emit_atomic_rmw@1480(call:2367) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw32OrU` | 0xFE/39 | 2368 | emit_atomic_rmw@1480(call:2369) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmwXor` | 0xFE/3A | 2370 | emit_atomic_rmw@1480(call:2371) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmwXor` | 0xFE/3B | 2372 | emit_atomic_rmw@1480(call:2373) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw8XorU` | 0xFE/3C | 2374 | emit_atomic_rmw@1480(call:2375) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw16XorU` | 0xFE/3D | 2376 | emit_atomic_rmw@1480(call:2377) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw8XorU` | 0xFE/3E | 2378 | emit_atomic_rmw@1480(call:2379) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw16XorU` | 0xFE/3F | 2380 | emit_atomic_rmw@1480(call:2381) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw32XorU` | 0xFE/40 | 2382 | emit_atomic_rmw@1480(call:2383) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmwXchg` | 0xFE/41 | 2384 | emit_atomic_rmw@1480(call:2385) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmwXchg` | 0xFE/42 | 2386 | emit_atomic_rmw@1480(call:2387) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | w2m:451(atomics) | rt.mem.atomic_rmw_xchg_i64 |
| `I32AtomicRmw8XchgU` | 0xFE/43 | 2388 | emit_atomic_rmw@1480(call:2389) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw16XchgU` | 0xFE/44 | 2390 | emit_atomic_rmw@1480(call:2391) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw8XchgU` | 0xFE/45 | 2392 | emit_atomic_rmw@1480(call:2393) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw16XchgU` | 0xFE/46 | 2394 | emit_atomic_rmw@1480(call:2395) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw32XchgU` | 0xFE/47 | 2396 | emit_atomic_rmw@1480(call:2397) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmwCmpxchg` | 0xFE/48 | 2398 | emit_atomic_cmpxchg@1502(call:2399) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | w2m:451(atomics) | rt.mem.atomic_rmw_cmpxchg_i32（比較+置換） |
| `I64AtomicRmwCmpxchg` | 0xFE/49 | 2400 | emit_atomic_cmpxchg@1502(call:2401) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw8CmpxchgU` | 0xFE/4A | 2402 | emit_atomic_cmpxchg@1502(call:2403) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I32AtomicRmw16CmpxchgU` | 0xFE/4B | 2404 | emit_atomic_cmpxchg@1502(call:2405) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw8CmpxchgU` | 0xFE/4C | 2406 | emit_atomic_cmpxchg@1502(call:2407) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw16CmpxchgU` | 0xFE/4D | 2408 | emit_atomic_cmpxchg@1502(call:2409) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | なし（atomics spec は CI 対象外。w2m:451 は一部のみ） | RMW: load+op+store 実装（単一スレッド前提）。整列は runtime で検査 |
| `I64AtomicRmw32CmpxchgU` | 0xFE/4E | 2410 | emit_atomic_cmpxchg@1502(call:2411) | mem_addr(:1303); BCE は非適用（emit_atomic_rmw/cmpxchg） | - | - | - | sync;mem-r;mem-w;trap | 8 | w2m:451(atomics) | rt.mem.atomic_rmw32_cmpxchg_u。結果は to_int64 |

## 7. テストカバレッジの現状（棚卸し所見）

| 体系 | 範囲 | 備考 |
|---|---|---|
| `wasm2moon_test.mbt`（26 tests） | 制御・メモリ・atomic・最適化・復元の主要経路 | 生 wasm バイト列 or WasmModule を直接構築 |
| `eval_ir_wbtest.mbt` (2) / `loop_store_wbtest.mbt` (1) | ParallelCopy / loop store 沈下 | 白箱 |
| `tools/eval_order_regression`（16 cases） | 評価順・trap 順序・host 呼び出し回数・R01-R05 | Node/wasm5 オラクル + legacy 3 モード |
| `tools/roundtrip/handwritten_suite.mbt`（12 cases） | trap 順序・メモリ OOB・grow・R01-R05 | engine + wasm5 |
| `tools/roundtrip`（moonc corpus + expr_gen） | i32/i64 の式生成・整数演算 | 型付き AST 生成。float は対象外 |
| `tools/spec_runner`（core_baseline.json） | 137 modules / js+native ratchet | **CI filter は i32,i64,conversions,memory*,data,block,loop,if,br*,call*,select,local_*,global,table_* のみ** |
| CI `stable_check.yml:102` | `CORE_SPEC_FILTER` | **f32/f64・float_misc・simd・threads を含まない** |

### 7.1 カテゴリ別カバレッジ判定

| category | 直接テスト | spec | 判定 |
|---|---|---|---|
| control | fib/br_if/if/recovery 等 | spec: br/if/block/loop/br_if/br_table/call/call_indirect/select/local_* | OK |
| reference | table.get externref の間接のみ | spec なし | **要整備** |
| parametric | select/drop は豊富 | spec: select_m0 | OK |
| variable | local/global は単体あり | spec: local_get/set, global_m0 は skip | OK |
| table | table.get のみ直接。set/size/grow/fill/copy/init は無し | spec: table_copy/grow は imports/linking で skip、table_size のみ | **要整備** |
| memory | load/store/size/grow/copy/fill は直接+spec あり。init/drop は無し | spec: memory*, memory_copy/fill/grow/size | **要整備** |
| const | i32/i64 あり。f32/f64 は無し | spec: i32/i64 | **要整備** |
| cmp-i32 | spec i32_m0 | spec: i32_m0 | OK |
| cmp-i64 | spec i64_m0 | spec: i64_m0 | OK |
| cmp-f32 | **無し** | spec なし | **要整備** |
| cmp-f64 | **無し** | spec なし | **要整備** |
| num-i32 | spec + 単体 | spec: i32_m0 | OK |
| num-i64 | spec + 単体（clz/ctz/popcnt 等） | spec: i64_m0 | OK |
| num-f32 | **無し（変換は conversions_m0、算術/比較は spec 外）** | spec なし | **要整備** |
| num-f64 | **無し（同上）** | spec なし | **要整備** |
| conv | spec conversions_m0 + 単体 | spec: conversions_m0 | OK |
| signext | if/else 多値テスト + spec | spec: i32/i64 に含まれる | OK |
| trunc-sat | spec conversions_m0 のみ（単体無し） | spec: conversions_m0 | **要整備** |
| atomic | w2m:451（一部）+ Phase 8: `internal/ssa/atomic_wbtest` 13 / `ssa_pass` 4 / `lower_wbtest` 8 / root 4 / e2e E67 7 cases | spec threads は CI filter 対象外（engine オラクルと比較） | **対応済み（Phase 8）** |

## 8. 疑義・リスク（Root 判断が必要なもの）

| ID | 重要度 | 内容 | 根拠（file:line） | 影響 Phase |
|---|---|---|---|---|
| Q1 | P0 | **SIMD 完全未対応**。decoder は 0xFD を `unsupported opcode` で拒否し、Instr に SIMD variant が無い。V128 値型だけは decode 可能。Phase 8 の「対応済み SIMD」は 0 件で、移行対象は存在しない。 | decoder.mbt:601, decoder.mbt:175, emitter_pkg.mbt:539 | 8 |
| Q2 | P1 | **float の conformance テストが無い**。CI の CORE_SPEC_FILTER に f32/f64/float_misc が無く、core_baseline にも float モジュールが無い。float の変換系は conversions_m0 で CI 検証されるが、算術・比較・丸め・min/max・const は spec filter 外で単体テストも無い（f32.convert_i64_s の出力文字列検査が唯一）。 | stable_check.yml:102, wasm2moon_test.mbt:445, tools/spec_runner/core_baseline.json | 6 |
| Q3 | P1 | **atomic/共有メモリの実行意味論が未実装**。runtime は単一スレッド前提で fence は no-op、notify は 0 固定、wait はブロックしない。整列が証明されると atomic load/store を通常 load/store に置換する。spec threads は CI 対象外。現行の「正しさ」はスレッド無し環境に限られる。 | emitter_rt.mbt:614-646, emitter_func.mbt:1347-1369, stable_check.yml:102 | 8 |
| Q4 | P1 | **bulk メモリ/テーブルのテスト空白**。memory.init / data.drop は単体・spec とも無し（data は baseline 未収録で ratchet 対象外）。table.set/size/grow/fill/copy/init/elem.drop も直接テストが無く、spec の table_copy/grow は imports/linking で skip。 | core_baseline.json, spec_runner main.mbt:823-850, wasm2moon_test.mbt | 7 |
| Q5 | P1 | **table.get/table.set の OOB trap 表現**。runtime は `self.tables[tidx][idx]` の raw FixedArray index で、明示的な "wasm trap: out of bounds table access" abort ではない。trap 種別・メッセージ・js/native 差の一致が未検証。 | emitter_pkg.mbt:229-236 | 7 |
| Q6 | P1 | **memory64 / multi-memory の silent 無視**。`Limits.is_memory64` を decode するが plan は使わず、アドレスは i32 前提。複数メモリは先頭 1 個のみ採用し、命令の mem_idx 即値（MemorySize/Grow/Copy/Fill/Init 等）を無視する。memory64 モジュールは誤変換し得る。 | decoder.mbt:212-220, emitter_func.mbt:137-146, 2146-2173 | 7 |
| Q7 | P2 | **typed select の制約**。`Select(Some(ts))` は `ts != [lt]` のとき TranspileError。参照型 2 種などの multi-type select は未対応。 | emitter_func.mbt:1919-1921 | 7 |
| Q8 | P1 | **trap 順序の契約**。現行は (a) may_trap 式の eager materialize（flush_stack/flush_trapping_stack）、(b) select の両辺 eager 化、(c) global/table/load の Snapshot、(d) trapping if 条件の bind で順序を守っている。SSA/ANF でも同じ「入力は計算済み」規約を維持しないと、評価順・trap 順序が壊れる。 | emitter_func.mbt:780-855,1922-1937, eval_ir.mbt:123-158 | 1-3 |
| Q9 | P2 | **符号拡張・回転の fact 精度**。I32/I64Extend8/16/32S と Rotl/Rotr は fact が Top のまま（emit_un/emit_bin）。正しさの問題ではないが、Phase 4/9 の範囲解析で改善余地。 | emitter_func.mbt:3308-3312, 2798-2799, 3128-3129 | 4,9 |
| Q10 | P2 | **mem_addr の 2GiB 実装上限**。`mem_addr` は和が 0x7FFFFFF0 超で OOB abort。Wasm32 の 4GiB 空間より狭く、BCE 省略や inline `(base+offset)` 経路との一貫性も要確認。 | emitter_rt.mbt:260-267 | 7,10 |
| Q11 | P3 | **Phase 割当の解釈**。マスタープロンプト Phase 4 の「拡張」を sign-extension と解釈して Phase 4 に置いた（Phase 7 の「拡張」はメモリ/一括操作側）。異論があれば表を更新する。 | master prompt §6 | 4,7 |
| Q12 | P1 | **定数式の別経路が 3 実装**。global 初期値・elem/data の offset は emit_instr を通らず、`eval_const_i32`（[I32Const] のみ、他は 0）、`eval_const_expr_mbt`（global 初期値）、meta JSON 出力の 3 経路で評価される。offset に global.get を使うと 0 として扱われ誤変換し得る。SSA では const-expr evaluator を一本化する必要。 | emitter_pkg.mbt:2-19, 803, 1225-1240 | 7 |
| Q13 | P2 | **Call 効果の不透明性**。Call/CallIndirect は callee の効果・trap 可能性が静的に不明。効果表では `call;reenter;trap` と保守的に扱うが、SSA では「呼び出しは順序を跨いで移動しない」ことを契約化する必要。 | emitter_func.mbt:1419-1477 | 7 |
| Q14 | P2 | **local の扱い**。legacy は mutated local を値 snapshot（local_facts/read_local）で扱う。SSA では local を値・phi・領域引数に置換するため、effects 列の `local-r/local-w` は設計上「値定義」に読み替える。 | emitter_func.mbt:1939-1973, eval_ir.mbt:161-172 | 2,3 |
| Q15 | P3 | **loop_store 最適化は 1 形状のみ**。`sink_countdown_store` は Loop(Empty) 内の厳密な 15 命令パターン（I32Const/LocalGet/I32Add 等/I32Store/I32Const/I32Load/LocalSet/LocalGet/I32Const(1)/I32Sub/LocalTee/BrIf）だけを対象にし、先頭 65532 バイト制約などの前提を持つ。SSA 移行時にこのパターン特化を一般化するかは未決。 | loop_store.mbt:5-90 | 3,7 |
| Q16 | P2 | **Wasm validation 層が無い**。decoder は構文解析のみで型スタック検証をせず、emitter の部分的チェック（stack underflow/型不一致/不正 index）だけが失敗を検出する。atomic は shared メモリ以外でも受理され、検証エラーは TranspileError として遅延して出る。SSA の Verifier 設計では「入力 Wasm は検証済み」を前提にできるか Root 判断が必要。 | decoder.mbt:239-605, emitter_func.mbt:997-1080, 2340-2412 | 1-3 |
| Q17 | P2 | **atomic の shared 必須検証が無い**。`memory.shared` は plan で MEM_SHARED 定数に使うだけで、atomic 命令の実行時に shared を検査しない。非 shared メモリへの atomic 命令も通常どおり動く（runtime は単一スレッド実装のため）。 | emitter_func.mbt:106-116, 2176-2412, emitter_rt.mbt:607-700 | 8 |

その他の注意（P3）:
- `F32Ceil/Floor/Trunc` は f64 経由で実装（`Float::from_double(@rt.f64_ceil(a.to_double()))`）。f32→f64 は正確なので値は一致するが、NaN payload のビット一致は要検証（emitter_func.mbt:3134-3145）。
- `F32Min/Max` の NaN/±0 規則は `@rt.f32_min/max` 実装依存。Wasm 仕様（NaN 伝播, -0<+0）との一致を Phase 6 で確認。
- メモリアクセスの `align` 即値は decoder が保持するが emitter は使わない（Wasm では align はヒントで、非整列アクセスは許容）。atomic のみ runtime が自然整列を検査する。
- `Drop` は operand を eager 評価してから `ignore()` する。SSA でも「drop は効果を消さない」契約が必要（マスタープロンプト §5）。
- `Unreachable`/`Return`/`Br`/`BrTable` の後続命令は emitter が出力しない。SSA では terminator と unreachable region を明示する必要。
- `RefFunc` は生 wasm func idx を Int で表現し、table も生 idx を保持する。call_indirect は `func_packed[idx]` で sig を取り出す。SSA でもこの表現（または型付き値）を維持する。

## 9. Phase 別の含意・次手順

- **Phase 1**（7 件）: Nop/Unreachable/Return/LocalGet/I32Const/I32Add/I32Mul。最小関数 e2e の範囲（Unreachable は design §15-4）。`i32.add/mul` の fact 更新（I32Fact::add/mul）と b2i/pred はまだ不要。
- **Phase 2**（5 件）: If/Drop/Select/LocalSet/LocalTee。trap 順序（Drop の flush_trapping_stack、Select の eager operand、If 条件の bind）が最初の関門。
- **Phase 3**（5 件）: Block/Loop/Br/BrIf/BrTable。多値・入れ子・ParallelCopy（eval_ir）を含む。到達不能（Unreachable）は Phase 1。
- **Phase 4**（65 件）: i32/i64 整数系 + 符号拡張 + wrap/extend。opt_range の fact と div トラップ省略、R01-R05 の RecoverExpr が密集。
- **Phase 6**（72 件）: float 系 + 変換/飽和。**Q2 のテスト空白を先に埋める**（f32/f64 の spec 追加または differential fixture）。NaN payload/±0/丸めの契約を決める。
- **Phase 7**（44 件）: メモリ・テーブル・参照・グローバル・call。**Q4/Q5/Q6/Q12** の前提整備（テスト、trap 表現、memory64/multi-memory の明示拒否、const-expr 一本化）が必要。
- **Phase 8**（67 件）: atomic。**Q3** の実行意味論（スレッド無し環境での仕様位置づけ）と、effects の `sync` を保持したまま SSA に移す設計判断が必要（Phase 8 で §13 のとおり 67 件を strict SSA 対応済み。SIMD は本表の対象外で `docs/simd` の 236 件を別集計）。

## 10. 付録: decoder の受理範囲と未対応

- 単一バイト opcode: 0x00-0xC4, 0xD0-0xD2。0xFC sub: 0-17。0xFE sub: 0x00-0x4E。
- 未対応: 0xFD（SIMD）, 0xFC の 18 以上（memory.discard 等）, 0xFE の範囲外, その他提案命令。decoder は `DecodeError` を返す。
- ValType: I32/I64/F32/F64/V128/FuncRef/ExternRef を受理。命令として V128 を生成/消費するものは無い。
- blocktype: Empty/Val/TypeIdx を受理。多値 block type は TypeIdx。
- `Limits`: shared/memory64 フラグを保持（ただし emitter は shared を MEM_SHARED 定数にのみ使用、memory64 は無視）。

## 11. 検算（読者が再実行できるコマンド）

`inventory.tsv` は `ast.mbt` の `enum Instr` から variant を機械抽出し、実装・テスト・エフェクト・Phase を対応付けたものである。
次のコマンドで「variant 集合・行数・順序の一致」と「実装行の実在」を検算できる（worktree ルートで実行）。

```bash
# 1. ast.mbt の Instr variant 名（順序どおり）
awk 'BEGIN{in_enum=0} /^pub\(all\) enum Instr \{/{in_enum=1; next} in_enum && /^\}/{exit} in_enum {
  line=$0; sub(/\/\/.*/, "", line); gsub(/^  +| +$/, "", line);
  if (line == "") next;
  name=line; sub(/\(.*/, "", name); sub(/ .*/, "", name); print name
}' ast.mbt > /tmp/ast_variants.txt
wc -l /tmp/ast_variants.txt            # 265 を期待

# 2. TSV の variant 列（1 行目ヘッダを除く）
tail -n +2 docs/ssa/inventory.tsv | cut -f1 > /tmp/tsv_variants.txt
wc -l /tmp/tsv_variants.txt            # 265 を期待

# 3. 集合・順序の一致
diff /tmp/ast_variants.txt /tmp/tsv_variants.txt && echo ORDER_AND_SET_EQUAL

# 4. 各 variant の emit_arm 行が実ソースに存在すること
#    （F32Eq|F64Eq などの共有腕 6 個は 2 variant が同じ行を指すため許容）
awk -F'\t' 'NR>1 {print $1"\t"$5}' docs/ssa/inventory.tsv | while IFS=$'\t' read -r v ln; do
  sed -n "${ln}p" emitter_func.mbt | grep -q "$v" || echo "MISSING $v @ $ln"
done | grep -v -E '^(F64Eq|F64Ne|F64Lt|F64Gt|F64Le|F64Ge) ' || echo ALL_ARM_LINES_OK

# 5. 未分類・Phase 集計（カテゴリ合計 265、Phase 合計 265）
awk -F'\t' 'NR>1 {c[$3]++; p[$13]++} END {
  for (k in c) print "category", k, c[k];
  for (k in p) print "phase", k, p[k];
}' docs/ssa/inventory.tsv
```

- `kind` 以外の列（tests/effects/phase/notes）は人が分類したものであり、コマンドでは検算できない。
  その根拠は各行の `emit_arm`/`emit_helpers`/`opt_range`/`recover_expr`/`loop_store`/`eval_ir` の行番号で示す。
- 生成スクリプト（分類 JSON → TSV/MD）は Phase 0 のローカル記録であり本 PR には含めない。

## 12. Root 判断（Phase 0 時点で確定する扱い）

§9 の疑義は、本移行の「既存挙動を維持し、新規機能を追加しない」原則に従って次のように扱う。
P0/P1 は移行の合格条件に影響し得るため Phase を明示し、P2/P3 は記録して後続で判断する。

| ID | 判断 | 対応 Phase / 記録先 |
|---|---|---|
| Q1 SIMD 未対応 | 事実として確定。`Instr` に SIMD variant は無く、「対応済み SIMD の移行」は 0 件。SIMD の新規実装は本ミッションの必須要件ではない（マスタープロンプト Phase 8 の「未対応 Wasm 提案の新規実装は必須ではない」）。既存の未対応を維持する。 | Phase 8 で棚卸し記録。最終報告に明記 |
| Q2 float テスト空白 | Phase 6 の**前提条件**。移行前に、移行対象 float 命令の差分/単体 fixture を追加する。CI の spec filter 追加は保護設定変更に当たるため、必要ならユーザー確認の上で独立 PR とする。 | Phase 6 |
| Q3 atomic/共有メモリ意味論 | 現行の単一スレッド実装を既存挙動として維持し、SSA 移行で意味を変えない。スレッド意味論の新規実装は範囲外（最終報告に既知制約として明記）。 | Phase 8 |
| Q4 bulk/table テスト空白 | Phase 7 で、移行対象命令のテストを追加する（既存 skip・ratchet は変更しない）。 | Phase 7 |
| Q5 table OOB の trap 表現 | 既存挙動を維持。移行で trap の種類・文言を変えない。trap 種別統一の改善は期待値変更を伴うため独立課題とする。 | Phase 7 / 最終報告 |
| Q6 memory64 / multi-memory の silent 無視 | 既知の非対応。本移行では decoder 受理挙動を変えない（公開挙動の変更はユーザー確認事項）。**誤変換し得る**ため、Phase 7 で「明示拒否」を独立 PR として提案するか Root が判断する。 | Phase 7 の前提として記録 |
| Q7 typed select の制約 | 既知制約。移行で拡張しない。 | Phase 7 |
| Q8 trap 順序の契約 | 設計契約 §1.2/§1.4/§4.5/§5 に反映済み。IR は演算列の順序を構造で保持し、効果順序 Verifier で検査する。 | Phase 1〜3 の差分 fixture |
| Q9 符号拡張・回転の fact 精度 | 正しさの問題ではなく最適化余地。Phase 9 の範囲解析改善候補として記録。 | Phase 9 |
| Q10 mem_addr の 2GiB 上限 | 既知の既存制約。移行では変更せず、Phase 10 のメモリ最適化評価で扱う。 | Phase 10 |
| Q11 Phase 割当の解釈 | 採用（sign-extension 5 件は Phase 4、Phase 7 の「拡張」はメモリ拡張/一括操作）。本表を正とする。 | Phase 4/7 |
| Q12 定数式の 3 実装 | Phase 1 では触らない（global init・elem/data offset は Legacy 経路のまま）。Phase 7 で const-expr evaluator の一本化を検討する。offset の `global.get` 誤変換は既知リスクとして記録。 | Phase 7 |
| Q13 Call の効果不透明性 | 呼び出しは効果（`call;reenter;trap`）として扱い、順序を跨いで移動しない。設計契約 §4.5 に反映済み。 | Phase 7 |
| Q14 local の扱い | 設計契約 §4.4（現在値への対応・状態スレッディング）に反映済み。effects 列の local-r/w は「値定義」に読み替える。 | Phase 2/3 |
| Q15 loop_store の特化 | Phase 3 の制御移行時、SSA 経路では Legacy の前処理 `sink_loop_stores` を適用しない（意味保存優先）。SSA 上のループ最適化として Phase 10 で再評価する。 | Phase 3/10 |
| Q16 Wasm validation 層が無い | 入力前提: 「現行 decoder が受理し、Legacy が処理できる Wasm」を正とする。SSA 経路は不正入力を `TranspileError` として表面化し、フォールバックで隠さない。Verifier は IR 内部構造のみを検査する（入力 Wasm の型検査器ではない）。 | Phase 1〜 |
| Q17 atomic の shared 必須検証が無い | Q3 と同じ。既存挙動を維持。 | Phase 8 |

## 13. Phase 8: atomic 67 命令の棚卸しと実装状況（SIMD と別集計）

- 集計対象: threads proposal の atomic 67 命令（0xFE）。SIMD 236 命令は `docs/simd/inventory.tsv` / `docs/simd/inventory.md` で別集計する。本節の 67 件は SIMD の件数・テストと合算しない。
- 内訳: atomic load 7 + atomic store 7 + atomic RMW/xchg 42（add/sub/and/or/xor/xchg × 7 形状）+ atomic cmpxchg 7 + wait 2 + notify 1 + fence 1 = **67**。
- 実装状況: **67/67 対応済み**（strict SSA decode→Builder→Verifier→dump→lower→生成パッケージ native 実行）。未対応を成功扱いするスタブ・Legacy フォールバックは無い。残件 0。
- テスト件数（Phase 8 追加分）: `internal/ssa/atomic_wbtest.mbt` 13 tests、`internal/ssa_pass/atomic_wbtest.mbt` 4 tests、`internal/moon_backend/lower_wbtest.mbt` 8 tests（`lower phase8 atomic`）、root `ssa_wbtest.mbt` 4 tests（A8）+ 既存 5 tests の未対応代表差し替え（A41/A63/A68/A100/A103）、e2e `tools/ssa_e2e` E67 系 7 cases（engine オラクル比較）。
- Legacy 経路（`decoder.mbt` / `ast.mbt` / `emitter_func.mbt` / `emitter_rt.mbt`）は従来どおり。SSA は同じ Runtime メソッドを 1:1 で呼ぶ。

| # | variant | opcode | wasm mnemonic | SSA IR | lower (rt.mem.*) | align (自然=一致) | effects | status |
|---:|---|---|---|---|---|---:|---|---|
| 1 | `MemoryAtomicNotify` | 0xFE/00 | `memory.atomic.notify` | `AtomicNotify` | `atomic_notify` | 2 | sync;mem-r;reenter;trap | 対応済み |
| 2 | `MemoryAtomicWait32` | 0xFE/01 | `memory.atomic.wait32` | `AtomicWait(Wait32)` | `atomic_wait32` | 2 | sync;mem-r;reenter;trap | 対応済み |
| 3 | `MemoryAtomicWait64` | 0xFE/02 | `memory.atomic.wait64` | `AtomicWait(Wait64)` | `atomic_wait64` | 3 | sync;mem-r;reenter;trap | 対応済み |
| 4 | `AtomicFence` | 0xFE/03 | `atomic.fence` | `AtomicFence` | `atomic_fence` | — | sync | 対応済み |
| 5 | `I32AtomicLoad` | 0xFE/10 | `i32.atomic.load` | `AtomicLoad(AtomicI32)` | `atomic_load_i32` | 2 | sync;mem-r;trap | 対応済み |
| 6 | `I64AtomicLoad` | 0xFE/11 | `i64.atomic.load` | `AtomicLoad(AtomicI64)` | `atomic_load_i64` | 3 | sync;mem-r;trap | 対応済み |
| 7 | `I32AtomicLoad8U` | 0xFE/12 | `i32.atomic.load8_u` | `AtomicLoad(AtomicI32_8U)` | `atomic_load_i8_u` | 0 | sync;mem-r;trap | 対応済み |
| 8 | `I32AtomicLoad16U` | 0xFE/13 | `i32.atomic.load16_u` | `AtomicLoad(AtomicI32_16U)` | `atomic_load_i16_u` | 1 | sync;mem-r;trap | 対応済み |
| 9 | `I64AtomicLoad8U` | 0xFE/14 | `i64.atomic.load8_u` | `AtomicLoad(AtomicI64_8U)` | `atomic_load_i64_8_u` | 0 | sync;mem-r;trap | 対応済み |
| 10 | `I64AtomicLoad16U` | 0xFE/15 | `i64.atomic.load16_u` | `AtomicLoad(AtomicI64_16U)` | `atomic_load_i64_16_u` | 1 | sync;mem-r;trap | 対応済み |
| 11 | `I64AtomicLoad32U` | 0xFE/16 | `i64.atomic.load32_u` | `AtomicLoad(AtomicI64_32U)` | `atomic_load_i64_32_u` | 2 | sync;mem-r;trap | 対応済み |
| 12 | `I32AtomicStore` | 0xFE/17 | `i32.atomic.store` | `AtomicStore(AtomicI32)` | `atomic_store_i32` | 2 | sync;mem-w;trap | 対応済み |
| 13 | `I64AtomicStore` | 0xFE/18 | `i64.atomic.store` | `AtomicStore(AtomicI64)` | `atomic_store_i64` | 3 | sync;mem-w;trap | 対応済み |
| 14 | `I32AtomicStore8` | 0xFE/19 | `i32.atomic.store8` | `AtomicStore(AtomicI32_8U)` | `atomic_store_8` | 0 | sync;mem-w;trap | 対応済み |
| 15 | `I32AtomicStore16` | 0xFE/1A | `i32.atomic.store16` | `AtomicStore(AtomicI32_16U)` | `atomic_store_16` | 1 | sync;mem-w;trap | 対応済み |
| 16 | `I64AtomicStore8` | 0xFE/1B | `i64.atomic.store8` | `AtomicStore(AtomicI64_8U)` | `atomic_store_8` | 0 | sync;mem-w;trap | 対応済み |
| 17 | `I64AtomicStore16` | 0xFE/1C | `i64.atomic.store16` | `AtomicStore(AtomicI64_16U)` | `atomic_store_16` | 1 | sync;mem-w;trap | 対応済み |
| 18 | `I64AtomicStore32` | 0xFE/1D | `i64.atomic.store32` | `AtomicStore(AtomicI64_32U)` | `atomic_store_i32` | 2 | sync;mem-w;trap | 対応済み |
| 19 | `I32AtomicRmwAdd` | 0xFE/1E | `i32.atomic.rmw.add` | `AtomicRmw(RmwAdd, AtomicI32)` | `atomic_rmw_add_i32` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 20 | `I64AtomicRmwAdd` | 0xFE/1F | `i64.atomic.rmw.add` | `AtomicRmw(RmwAdd, AtomicI64)` | `atomic_rmw_add_i64` | 3 | sync;mem-r;mem-w;trap | 対応済み |
| 21 | `I32AtomicRmw8AddU` | 0xFE/20 | `i32.atomic.rmw8.add_u` | `AtomicRmw(RmwAdd, AtomicI32_8U)` | `atomic_rmw8_add_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 22 | `I32AtomicRmw16AddU` | 0xFE/21 | `i32.atomic.rmw16.add_u` | `AtomicRmw(RmwAdd, AtomicI32_16U)` | `atomic_rmw16_add_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 23 | `I64AtomicRmw8AddU` | 0xFE/22 | `i64.atomic.rmw8.add_u` | `AtomicRmw(RmwAdd, AtomicI64_8U)` | `atomic_rmw8_add_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 24 | `I64AtomicRmw16AddU` | 0xFE/23 | `i64.atomic.rmw16.add_u` | `AtomicRmw(RmwAdd, AtomicI64_16U)` | `atomic_rmw16_add_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 25 | `I64AtomicRmw32AddU` | 0xFE/24 | `i64.atomic.rmw32.add_u` | `AtomicRmw(RmwAdd, AtomicI64_32U)` | `atomic_rmw32_add_u` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 26 | `I32AtomicRmwSub` | 0xFE/25 | `i32.atomic.rmw.sub` | `AtomicRmw(RmwSub, AtomicI32)` | `atomic_rmw_sub_i32` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 27 | `I64AtomicRmwSub` | 0xFE/26 | `i64.atomic.rmw.sub` | `AtomicRmw(RmwSub, AtomicI64)` | `atomic_rmw_sub_i64` | 3 | sync;mem-r;mem-w;trap | 対応済み |
| 28 | `I32AtomicRmw8SubU` | 0xFE/27 | `i32.atomic.rmw8.sub_u` | `AtomicRmw(RmwSub, AtomicI32_8U)` | `atomic_rmw8_sub_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 29 | `I32AtomicRmw16SubU` | 0xFE/28 | `i32.atomic.rmw16.sub_u` | `AtomicRmw(RmwSub, AtomicI32_16U)` | `atomic_rmw16_sub_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 30 | `I64AtomicRmw8SubU` | 0xFE/29 | `i64.atomic.rmw8.sub_u` | `AtomicRmw(RmwSub, AtomicI64_8U)` | `atomic_rmw8_sub_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 31 | `I64AtomicRmw16SubU` | 0xFE/2A | `i64.atomic.rmw16.sub_u` | `AtomicRmw(RmwSub, AtomicI64_16U)` | `atomic_rmw16_sub_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 32 | `I64AtomicRmw32SubU` | 0xFE/2B | `i64.atomic.rmw32.sub_u` | `AtomicRmw(RmwSub, AtomicI64_32U)` | `atomic_rmw32_sub_u` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 33 | `I32AtomicRmwAnd` | 0xFE/2C | `i32.atomic.rmw.and` | `AtomicRmw(RmwAnd, AtomicI32)` | `atomic_rmw_and_i32` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 34 | `I64AtomicRmwAnd` | 0xFE/2D | `i64.atomic.rmw.and` | `AtomicRmw(RmwAnd, AtomicI64)` | `atomic_rmw_and_i64` | 3 | sync;mem-r;mem-w;trap | 対応済み |
| 35 | `I32AtomicRmw8AndU` | 0xFE/2E | `i32.atomic.rmw8.and_u` | `AtomicRmw(RmwAnd, AtomicI32_8U)` | `atomic_rmw8_and_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 36 | `I32AtomicRmw16AndU` | 0xFE/2F | `i32.atomic.rmw16.and_u` | `AtomicRmw(RmwAnd, AtomicI32_16U)` | `atomic_rmw16_and_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 37 | `I64AtomicRmw8AndU` | 0xFE/30 | `i64.atomic.rmw8.and_u` | `AtomicRmw(RmwAnd, AtomicI64_8U)` | `atomic_rmw8_and_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 38 | `I64AtomicRmw16AndU` | 0xFE/31 | `i64.atomic.rmw16.and_u` | `AtomicRmw(RmwAnd, AtomicI64_16U)` | `atomic_rmw16_and_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 39 | `I64AtomicRmw32AndU` | 0xFE/32 | `i64.atomic.rmw32.and_u` | `AtomicRmw(RmwAnd, AtomicI64_32U)` | `atomic_rmw32_and_u` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 40 | `I32AtomicRmwOr` | 0xFE/33 | `i32.atomic.rmw.or` | `AtomicRmw(RmwOr, AtomicI32)` | `atomic_rmw_or_i32` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 41 | `I64AtomicRmwOr` | 0xFE/34 | `i64.atomic.rmw.or` | `AtomicRmw(RmwOr, AtomicI64)` | `atomic_rmw_or_i64` | 3 | sync;mem-r;mem-w;trap | 対応済み |
| 42 | `I32AtomicRmw8OrU` | 0xFE/35 | `i32.atomic.rmw8.or_u` | `AtomicRmw(RmwOr, AtomicI32_8U)` | `atomic_rmw8_or_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 43 | `I32AtomicRmw16OrU` | 0xFE/36 | `i32.atomic.rmw16.or_u` | `AtomicRmw(RmwOr, AtomicI32_16U)` | `atomic_rmw16_or_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 44 | `I64AtomicRmw8OrU` | 0xFE/37 | `i64.atomic.rmw8.or_u` | `AtomicRmw(RmwOr, AtomicI64_8U)` | `atomic_rmw8_or_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 45 | `I64AtomicRmw16OrU` | 0xFE/38 | `i64.atomic.rmw16.or_u` | `AtomicRmw(RmwOr, AtomicI64_16U)` | `atomic_rmw16_or_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 46 | `I64AtomicRmw32OrU` | 0xFE/39 | `i64.atomic.rmw32.or_u` | `AtomicRmw(RmwOr, AtomicI64_32U)` | `atomic_rmw32_or_u` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 47 | `I32AtomicRmwXor` | 0xFE/3A | `i32.atomic.rmw.xor` | `AtomicRmw(RmwXor, AtomicI32)` | `atomic_rmw_xor_i32` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 48 | `I64AtomicRmwXor` | 0xFE/3B | `i64.atomic.rmw.xor` | `AtomicRmw(RmwXor, AtomicI64)` | `atomic_rmw_xor_i64` | 3 | sync;mem-r;mem-w;trap | 対応済み |
| 49 | `I32AtomicRmw8XorU` | 0xFE/3C | `i32.atomic.rmw8.xor_u` | `AtomicRmw(RmwXor, AtomicI32_8U)` | `atomic_rmw8_xor_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 50 | `I32AtomicRmw16XorU` | 0xFE/3D | `i32.atomic.rmw16.xor_u` | `AtomicRmw(RmwXor, AtomicI32_16U)` | `atomic_rmw16_xor_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 51 | `I64AtomicRmw8XorU` | 0xFE/3E | `i64.atomic.rmw8.xor_u` | `AtomicRmw(RmwXor, AtomicI64_8U)` | `atomic_rmw8_xor_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 52 | `I64AtomicRmw16XorU` | 0xFE/3F | `i64.atomic.rmw16.xor_u` | `AtomicRmw(RmwXor, AtomicI64_16U)` | `atomic_rmw16_xor_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 53 | `I64AtomicRmw32XorU` | 0xFE/40 | `i64.atomic.rmw32.xor_u` | `AtomicRmw(RmwXor, AtomicI64_32U)` | `atomic_rmw32_xor_u` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 54 | `I32AtomicRmwXchg` | 0xFE/41 | `i32.atomic.rmw.xchg` | `AtomicRmw(RmwXchg, AtomicI32)` | `atomic_rmw_xchg_i32` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 55 | `I64AtomicRmwXchg` | 0xFE/42 | `i64.atomic.rmw.xchg` | `AtomicRmw(RmwXchg, AtomicI64)` | `atomic_rmw_xchg_i64` | 3 | sync;mem-r;mem-w;trap | 対応済み |
| 56 | `I32AtomicRmw8XchgU` | 0xFE/43 | `i32.atomic.rmw8.xchg_u` | `AtomicRmw(RmwXchg, AtomicI32_8U)` | `atomic_rmw8_xchg_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 57 | `I32AtomicRmw16XchgU` | 0xFE/44 | `i32.atomic.rmw16.xchg_u` | `AtomicRmw(RmwXchg, AtomicI32_16U)` | `atomic_rmw16_xchg_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 58 | `I64AtomicRmw8XchgU` | 0xFE/45 | `i64.atomic.rmw8.xchg_u` | `AtomicRmw(RmwXchg, AtomicI64_8U)` | `atomic_rmw8_xchg_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 59 | `I64AtomicRmw16XchgU` | 0xFE/46 | `i64.atomic.rmw16.xchg_u` | `AtomicRmw(RmwXchg, AtomicI64_16U)` | `atomic_rmw16_xchg_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 60 | `I64AtomicRmw32XchgU` | 0xFE/47 | `i64.atomic.rmw32.xchg_u` | `AtomicRmw(RmwXchg, AtomicI64_32U)` | `atomic_rmw32_xchg_u` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 61 | `I32AtomicRmwCmpxchg` | 0xFE/48 | `i32.atomic.rmw.cmpxchg` | `AtomicCmpxchg(AtomicI32)` | `atomic_rmw_cmpxchg_i32` | 2 | sync;mem-r;mem-w;trap | 対応済み |
| 62 | `I64AtomicRmwCmpxchg` | 0xFE/49 | `i64.atomic.rmw.cmpxchg` | `AtomicCmpxchg(AtomicI64)` | `atomic_rmw_cmpxchg_i64` | 3 | sync;mem-r;mem-w;trap | 対応済み |
| 63 | `I32AtomicRmw8CmpxchgU` | 0xFE/4A | `i32.atomic.rmw8.cmpxchg_u` | `AtomicCmpxchg(AtomicI32_8U)` | `atomic_rmw8_cmpxchg_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 64 | `I32AtomicRmw16CmpxchgU` | 0xFE/4B | `i32.atomic.rmw16.cmpxchg_u` | `AtomicCmpxchg(AtomicI32_16U)` | `atomic_rmw16_cmpxchg_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 65 | `I64AtomicRmw8CmpxchgU` | 0xFE/4C | `i64.atomic.rmw8.cmpxchg_u` | `AtomicCmpxchg(AtomicI64_8U)` | `atomic_rmw8_cmpxchg_u` | 0 | sync;mem-r;mem-w;trap | 対応済み |
| 66 | `I64AtomicRmw16CmpxchgU` | 0xFE/4D | `i64.atomic.rmw16.cmpxchg_u` | `AtomicCmpxchg(AtomicI64_16U)` | `atomic_rmw16_cmpxchg_u` | 1 | sync;mem-r;mem-w;trap | 対応済み |
| 67 | `I64AtomicRmw32CmpxchgU` | 0xFE/4E | `i64.atomic.rmw32.cmpxchg_u` | `AtomicCmpxchg(AtomicI64_32U)` | `atomic_rmw32_cmpxchg_u` | 2 | sync;mem-r;mem-w;trap | 対応済み |

- `align` 列は memarg align に要求する自然アラインメント指数（`2^align = access width`）。atomic は非 atomic の `align <= natural` ではなく **一致** を要求する（`fence` は memarg なし）。
- effects 列は Legacy 棚卸しの語彙（`sync;mem-r;trap` 等）。SSA の Effect では対応するフラグ（`sync=true` 等）を立て、`orders_ops=true`・DCE 不可とする（`docs/ssa/memory-effects.md` §11）。
- shared flag: threads 仕様は atomic の検証条件に shared を要求せず、shared/unshared の両方で有効。wait のみ unshared で実行時 trap する仕様だが、既存 Legacy runtime は単一スレッド近似で shared を検査しないため、SSA も Legacy と同じ挙動を維持する（Q3/Q17 の既知制約。e2e は shared で wait/notify を、unshared で wait 以外の atomic を検証する）。
- 検算: `awk -F'\t' 'NR>1 && $3=="atomic" {n++} END {print n}' docs/ssa/inventory.tsv` は 67。各 atomic 行の `notes` と `tests` に Phase 8 SSA 実装・テストの根拠を付記した（行数・variant 集合・順序は Phase 0 の 265 行から不変）。
