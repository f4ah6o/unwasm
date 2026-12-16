# Phase 0: 正常・負例 fixture 目録（Phase 0 レビュー後改訂 v2）

> **Phase 14 完了注記**: Phase 14 で Legacy 経路・fallback 切替・旧 API/CLI（SsaMode 等）を撤去した。
> 本稿の `fallback` / `SsaMode` / `--ssa` の記述は Phase 0〜13 時点の履歴である。
> 現行仕様は `docs/ssa/design.md` §9 / §12.34 を参照。

- 対象: wasm2moon Structured SSA 移行
- base SHA: `3f5622bd1a6480040058c26ae583ce73bea1102c`
- 契約: 本ディレクトリの [design.md](design.md)（以下 design）§4〜§6, §9, §11, §12, §15
- **改訂 v2（Phase 0 独立レビュー P1-01〜P1-07 / P2-04・P2-05 対応）**: 分岐ラベル（自己/関数ラベル）、
  ネスト return、関数本体の状態出口、`Region.param_values`、Phase 1 範囲（7 命令・i64.const は Phase 2/4）、
  適格性（型・多値・可変 local）、効果順序（制御を含む）、dump v1 を design 側で確定した。
  本文で食い違う箇所は本節と design §15 を正とする。
- 実装参照: 本リポジトリ（Phase 0 時点の base SHA。本目録作成では追跡ファイルを変更していない）
- 作成日: 2026-12-14
- 役割: Phase 1 実装 PR でコード化する手書き fixture の「ID・目的・入力・期待結果・検査方法」を一意に固定する。**本 Phase 0 では実装もテスト追加もしない。**

## 0. 位置づけ

- 設計 §6.4 の Verifier 負例、§11 の unit/golden/差分/e2e、§12 の Phase 1 合格条件を、そのまま実行できる粒度の fixture へ分解した。
- 既存テストの期待値・skip・ratchet は一切変更しない（§1.8）。fixture はすべて**新規ファイル**へ追加する。
- ID は本目録内で一意。実装時はそのままテスト名に使う（例: `test "A03 i32.add"`）。
- v30 総数 **274**（A93 / B21 / C24 / P5 / D8 / E63 / S60）。Phase 1 = 68、Phase 2a = 19、Phase 3 = 23、Phase 4 = 28、Phase 5 = 27、S1 1、S2 2、Phase 6 = 6、Phase 7-memory-1 = 6、S3a = 3、S3b = 4、S4-pre = 3、S4a = 4、S4b = 4、S4c = 4、S4d = 4、S4e = 4、S4f = 4、S5a = 4、S5b = 4、Phase 7-global = 4（A95-A97 / E59）、S6b = 1（E60）、Phase 7-call = 4（A98-A100 / E61）、Phase 7-indirect = 4（A101-A103 / E62）、Phase 7-validation = 4（A104-A107）、S7b = 2（A108 / E63）、Phase 9 = 8（S09: S-CONSTPROP-* / S-CSE-* / S-DCE-* / S-RANGE-*）、Phase 10 = 16（S10: S-ADDR-* / S-BCE-* / S-LOAD-FWD-* / S-STORE-ELIM-* / S-LICM-*）、Phase 11 = 9（S11: S-EXPR-pos/mem/i64-store8/load-multi/trap-order/multi-call/call-once/simd/atomic）。決定は §9。Phase 8 の A8（root 4 tests）と E67 7 cases は §12.28 と e2e README を参照（本表の総数には含めない）。

## 1. 記法と共通前提

### 1.1 Wasm 入力（セクション配列）

既存 `wasm2moon_test.mbt` の `make_wasm(sections : Array[(Int32, Array[Int32])])` と同形で書く。Phase 1 の新規 wbtest では同ヘルパを新ファイル内に定義する（既存 `_test.mbt` のヘルパは別テストパッケージから見えないため。既存ファイルは改変しない）。

```
共通形（export "f" = func 0）:
  sections = [(1, T), (3, [1, 0]), (7, [1, 1, 0x66, 0, 0]), (10, C)]

T(p, r)   = [1, 0x60, <p の型数>, p の型..., <r の型数>, r の型...]   （型 1 個）
C(body)   = [1, <body 長>, body...]                                  （code 1 個）
body      = [0x00 (非パラメータ local 宣言数 0), 命令..., 0x0b (end)]
型        : i32=0x7f, i64=0x7e, f32=0x7d, f64=0x7c
命令      : local.get=0x20+u32 / i32.const=0x41+s32 / i64.const=0x42+s64 /
            i32.add=0x6a / i32.mul=0x6c / i32.div_s=0x6d / i32.rem_s=0x6f /
            return=0x0f / unreachable=0x00 / block=0x02+bt / br=0x0c+u32 / end=0x0b
            符号付き LEB の実測値: 42=[0x2a], 1=[0x01], 5=[0x05], 7=[0x07], 99=[0xe3, 0x00], -1=[0x7f]
```

### 1.2 手組み IR 記法

`internal/ssa` の pub 型を直接構築する（Verifier に Builder を通さない。§6.4 の「手組み IR」）。略記:

```
Func  = { params:[..], results:[..], locals:[..], mutable_locals:[..], values:[..],
          body: Region }
Region= { label: none | L<label.index>, params:[..], results:[..],
          value_params:n, value_results:n, ops:[..], term:<Term> }
op    = Const(v<i>:<ty>, <lit>) | Bin(<op> : v<a>, v<b> -> v<c>)
      | Block(entry=[..], R<label>, out=[..]) | Loop(..) | If(v<i>, entry, then, else, out)
Term  = Yield([..]) | Br(L<l>, [..]) | BrTable(v<i>, [L..], [..]) | Return([..]) | Unreachable
```

- `v<i>` は `ValueId.index`。値の出現順の規約は §6.1 のダンプ規約と同じ（関数引数 → 領域引数 → 演算出力、深さ優先）。
- C 系 fixture は `internal/ssa` の新規 whitebox テスト（`fixtures_wbtest.mbt`）に置く。design §6.4 の `internal/ssa/fixtures` という文言は、この whitebox ファイルで満たす（公開 API を増やさない。別パッケージ化は Phase 1 で不要と判断）。

### 1.3 エラーコード（Phase 1 で凍結する提案）

Verifier（design §6 の「(code, message, 位置)」の code。位置は `region_path` と `op_index`）:

| code | 検査 | design |
|---|---|---|
| `E_SSA_UNDEF_VALUE` | 値 ID が `Func.values` の範囲外・未定義 | §6.1.1 |
| `E_SSA_TYPE_MISMATCH` | 値型と使用側要求の不一致 | §6.1.2 |
| `E_SSA_DUP_DEF` | 同一 ValueId の二重定義 | §6.1.1 |
| `E_SSA_USE_BEFORE_DEF` | 同一領域内で定義前の使用 | §6.1.3 |
| `E_SSA_OUT_OF_SCOPE` | 子領域の値を親で使用（語彙スコープ） | §6.1.3 |
| `E_SSA_BAD_LABEL` | 分岐先が未知、または子孫ラベル（自己/外側は許可） | §6.1.8 |
| `E_SSA_BR_ARITY` | Br/BrIf/BrTable の引数個数不一致 | §6.1.8-10 |
| `E_SSA_BR_TYPE` | 分岐引数の型不一致（Wasm 型列 ++ 状態値列） | §4.2, §6.1.8-10 |
| `E_SSA_BRTABLE_TYPE` | br_table ターゲット間の Wasm 型列不一致 | §6.1.10 |
| `E_SSA_IF_ARM` | If 両枝の params/results 不一致 | §6.1.5 |
| `E_SSA_YIELD_ARITY` | Yield の arity・型が領域 results と不一致 | §6.1.7 |
| `E_SSA_RET_ARITY` | Return の arity・型が Func.results と不一致 | §6.1.11 |
| `E_SSA_STATE_ARITY` | 状態引数/結果の個数が mutable_locals と不一致 | §6.1.14, §6.1.16 |
| `E_SSA_STATE_TYPE` | 状態引数/結果の型が mutable_locals の型と不一致 | §6.1.14 |
| `E_SSA_STATE_ORDER` | mutable_locals が昇順・一意でない | §6.1.14 |
| `E_SSA_EFFECT_ORDER` | 効果演算の pos が実行順に狭義単調増加でない | §6.2 |
| `E_SSA_BLOCK_INPUT` | Block 入口引数が領域 params と不一致 | §6.1.5 |
| `E_SSA_BLOCK_OUT` | `Block`/`Loop`/`If` の出力 ValueId の個数・型が領域 results と不一致 | §6.1.6 |
| `E_SSA_STATE_LAYOUT` | `value_param_count`/`value_result_count` と mutable_locals の整合不正 | §6.1.14 |
| `E_SSA_PARAM_TYPE` | `param_values` の型・個数が params と不一致 | §6.1.4 |
| `E_SSA_LOCAL_INDEX` | local 添字が範囲外・`mutable_locals` 外（Phase 2a） | §6.1.13 |
| `E_SSA_LOCAL_STATE` | 状態写像に無い可変 local の `LocalGet`・使用前状態参照（Phase 2a） | §6.1.13 |
| `E_SSA_LOCAL_TYPE` | local 操作の型不一致（Phase 2a） | §6.1.13 |
| `E_SSA_SELECT_TYPE` | `Select` の cond/枝/out 型不一致（Phase 2a） | §6.1.15 |
| `E_SSA_INIT` | `local_inits` / 合成 init `Const` の形状・型・pos 違反（Phase 2a） | §6.1.13 |


Builder（`pub(all) suberror BuildError` を新設する提案。Root の `ssa_build.mbt` が返す）:

| code | 検査 |
|---|---|
| `E_SSA_BUILD_STACK_UNDERFLOW` | オペランドスタック不足 |
| `E_SSA_BUILD_TYPE_MISMATCH` | オペランド型不一致 |
| `E_SSA_BUILD_BAD_BRANCH` | 分岐深さが領域数を超える |
| `E_SSA_BUILD_BAD_LOCAL` | local 添字が範囲外・非パラメータ（Phase 1） |
| `E_SSA_BUILD_TERM_MISSING` | 終端未設定（`Region.term` は非 Optional のため型では表現不能。`Builder::finish()` が返す） |
| `E_SSA_BUILD_BAD_REGION` | end/else の対応不正、未クローズ領域、else 省略の合成不能（Phase 3） |
| `E_SSA_BUILD_RET_ARITY` | return/yield の値個数が関数 results と不一致 |

モード・フォールバック（`TranspileError(String)` を維持し、メッセージ先頭にコードを置く提案）:

| code | 検査 |
|---|---|
| `E_SSA_NOT_ELIGIBLE`（メッセージのみ） | strict モードで不適格関数（理由は `ssa_eligibility_reason` の理由キー。`type:<name>` / `multi-value-result` / `mutable-local` / `<mnemonic>@<idx>`）。専用コードは付けず `strict SSA: function #N is not eligible: <reason>` の形にする |

- Verifier の message 本文は golden 化しない（code と位置のみ assert）。文言変更でテストが壊れないようにする。
- `BuildError` は `internal/ssa` ではなく Root（早見判定を持つ側）に置く案を第一候補とする。Builder 自体を `internal/ssa` に置くなら型は `internal/ssa` に置き、Root が包む。

### 1.4 検査の置き場所

| 分類 | 置き場所（新規ファイル） | 実行 |
|---|---|---|
| A 正常系（Wasm→IR） | `ssa_fixtures_wbtest.mbt`（Root whitebox） | `moon test` |
| B Builder 負例 | 同上 | `moon test` |
| C Verifier 負例 | `internal/ssa/fixtures_wbtest.mbt` | `moon test` |
| D dump/golden | wasm 由来は Root `ssa_fixtures_wbtest.mbt`、手組み IR 由来の文法テストは `internal/ssa/dump_wbtest.mbt`、CLI は `cmd` | `moon test` / CLI |
| E e2e | `tools/ssa_e2e/`（新規ツール） | `moon run --target native tools/ssa_e2e` |

A 系は Root の `ssa_build`（Wasm AST `Instr` → Builder）を通す。`internal/ssa` は Root を import しない（design §3）ため、A/B を `internal/ssa` 側に置かない。

## 2. 総数と内訳

| 分類 | 件数 | 内訳 |
|---|---|---|
| A Wasm 入力の正常系 | 93 | A01-A40 / A50-A53 / A60-A108 |
| B Builder 負例・モード判定 | 21 | B01-B21（B05 は (a) 成功/(b) underflow、B06-B21 はモード・適格性） |
| C Verifier 負例 | 24 | C01-C24 |
| P 構造正常系（Verifier） | 5 | P01-P05 |
| D golden / dump 決定性 | 8 | D01-D08 |
| E e2e（実行） | 63 | E01-E63（E10 は 3 variant、E41-E49 は SIMD/float/memory、E50 は S4 前確認、E51-S4a、E52-S4b、E53-S4c、E54-S4d、E55-S4e、E56-S4f、E57-S5a、E58-S5b、E59-Phase7 global、E60-S6b、E61-Phase7 call、E62-Phase7 indirect、E63-S7b） |
| S 簡約 e2e（ON/OFF/engine） | 60 | S-R01..R05 + S-ALL（Phase 5）+ S09 Phase 9（8）+ S10 Phase 10（16）+ S11 Phase 11（9: S-EXPR-pos/mem/i64-store8/load-multi/trap-order/multi-call/call-once/simd/atomic） |
| **合計** | **274** | Phase 1 68 / Phase 2a 19 / Phase 3 23 / Phase 4 28 / Phase 5 27 / Phase 9 8 / Phase 10 16 / Phase 11 9 / S1 1 / S2 2 / Phase 6 6 / Phase 7-memory-1 6 / S3a 3 / S3b 4 / S4-pre 3 / S4a 4 / S4b 4 / S4c 4 / S4d 4 / S4e 4 / S4f 4 / S5a 4 / S5b 4 / Phase 7-global 4 / S6b 1 / Phase 7-call 4 / Phase 7-indirect 4 / Phase 7-validation 4 / S7b 2（§8） |

- B のうち B06〜B12 は「エラーでなくモード判定（フォールバック/strict/適格性）」であり、期待結果は失敗ではなく
  統計・生成物・例外で検査する。B05 は (a) 成功（余剰スタック破棄）と (b) underflow の 2 変種。
- C の「終端欠落」は型で表現できないため Builder の `finish()` エラーで検査し、C 表には置かない。

## 3. A. Wasm 入力の正常系（Builder 経由）

すべて §1.1 の共通形（export `f`）。`C(body)` の body 長は配列から機械的に算出する。

| ID | 目的 | params→results | body 配列 | 期待 IR（要約） | 検査 | Phase |
|---|---|---|---|---|---|---|
| A01 | 引数 + `local.get`（非可変は演算を生成しない） | i32→i32 | `[0x00, 0x20, 0x00, 0x0b]` | ops=[] / `Yield([v0])` | Root wbtest: IR assert（ops=[]）と Verifier OK、E07 で実行値 | 1 |
| A02 | `i32.const` | —→i32 | `[0x00, 0x41, 0x2a, 0x0b]` | `Const(v0, I32 42)` / `Yield([v0])` | D02 golden と IR assert | 1 |
| A03 | `i32.add` | i32,i32→i32 | `[0x00, 0x20, 0x00, 0x20, 0x01, 0x6a, 0x0b]` | `Bin(I32Add, v0, v1→v2)` pos=2 / `Yield([v2])` | D03 golden、E01 | 1 |
| A04 | `i32.mul` | i32,i32→i32 | `[0x00, 0x20, 0x00, 0x20, 0x01, 0x6c, 0x0b]` | `Bin(I32Mul, v0, v1→v2)` / `Yield([v2])` | IR assert | 1 |
| A05 | `return` + 以降の到達不能コード破棄 | i32→i32 | `[0x00, 0x20, 0x00, 0x41, 0x01, 0x6a, 0x0f, 0x41, 0x2a, 0x0b]` | `Const(v1,1)` pos=1, `Bin(add,v0,v1→v2)` pos=2, `Return([v2])`。pos=4 の `i32.const 42` は IR に無い | D04 golden、E08 | 1 |
| A06 | 0 引数・0 戻り | —→— | `[0x00, 0x0b]` | ops=[] / `Yield([])`、`-> Unit` 生成 | IR assert、E06（OK:void） | 1 |
| A07 | 定数 + mul/add の組み合わせ | i32→i32 | `[0x00, 0x20, 0x00, 0x41, 0x05, 0x6c, 0x41, 0x07, 0x6a, 0x0b]` | Const5, BinMul, Const7, BinAdd の順で pos 昇順 / `Yield([v4])` | IR assert、E03（5→32） | 1 |
| A08 | `unreachable` 後の未到達コード破棄 | —→i32 | `[0x00, 0x00, 0x41, 0x01, 0x0b]` | ops=[] / `Terminator::Unreachable`。後続 `i32.const 1` は構築しない | D05 golden、E09（trap） | 1（§15-4 で確定） |
| A09 | 到達不能ブロック（`return` 後の Wasm `block`） | —→i32 | `[0x00, 0x41, 0x01, 0x0f, 0x02, 0x7f, 0x41, 0x02, 0x0b, 0x0b]` | ops=[Const(v0,1)] / `Return([v0])`。`return` で事前判定の走査を打ち切るため `block` は不適格理由にならず、IR にも現れない（design §5.5/§15-4） | IR assert（Block op 0 個）、strict SSA 成功 | 1 |
| A10 | 複数関数 + DCE 対象 | ()→i32 と (i32)→i32 | 特殊（下記） | DCE on: func #0 のみ / off: func #0,#1 昇順 | IR assert、D06、生成物に f_1 が無いこと | 1 |
| A11 | `i64.const`（正の小値） | —→i64 | `[0x00, 0x42, 0x05, 0x0b]` | Phase 4: `Const(I64 5)` / `Yield([v0])`。dump `v0 = const 5 : i64`、生成 `5L` | IR assert + E04 strict 実行 | 4 |
| A12 | `i64.const`（-1、符号・ビット保持） | —→i64 | `[0x00, 0x42, 0x7f, 0x0b]` | Phase 4: `Const(I64 -1)`。生成 `-1L`、MIN も保持 | golden + E05 strict 実行（`OK:i64:0xffffffffffffffff`） | 4 |
| A13 | `local.set` + `local.get`（状態反映） | (i32,i32)→i32, local 1 i32 | `get0, set1, get1` | 可変 local の状態写像・`init l1` 行・`let mut l_1` | Root wbtest + E11 | 2a |
| A14 | `local.tee` | (i32,i32)→i32, local 1 i32 | `get0, tee1, ...` | tee は状態更新 + 新 ValueId 出力 | dump golden | 2a |
| A15 | `select`（両辺評価済み） | (i32,i32,i32)→i32 | `get0, get1, get2, select` | `Select(cond,a,b,out)`、生成は if 式 | E13 | 2a |
| A16 | `drop`（効果保持） | ()→i32 | `const5, drop, div` 等 | 純粋値は DCE、trap 定義は残る | dump/golden | 2a |
| A17 | `i32.div_s`/`div_u`（ゼロ除算・MIN/-1 trap） | (i32,i32)→i32 | `get0,get1,div_s` | 生成 rt の trap 条件を assert、E14 | E14 | 2a |
| A18 | `i64.div_s`/`div_u`（trap 含む） | (i64,i64)→i64 | 同上 | `@rt.i64_div_s` ガード | E16 | 2a |
| A19 | 値を返す `if` | (i32)→i32 | `if (x) then 1 else 2` | `If` op + 両枝 region、`if cond != 0 {{...}} else {{...}}` | root + e2e E21 | 3 |
| A20 | `block` の自己ラベル脱出 | —→i32 | `block (result i32) { 7; br 0 }` | `Block` 領域 + self `Br`、break 脱出 | E22 | 3 |
| A21 | `loop` continue / 合計 | (i32)→i32 | loop + br_if + local 状態 | Loop 領域 + continue、状態 loop 運搬 | E23 | 3 |
| A22 | `br_table` dispatch | (i32)→i32 | br_table で分岐 | `Terminator::BrTable`、default 先頭 | E24 | 3 |
| A23 | 入れ子 block/loop/if | —→i32 | 3 段入れ子 | dump/生成コードの入れ子深さ | E25 | 3 |
| A24 | 多値ブロック結果 | —→(i32,i64) | block で 2 値返し | 多値 block + タプル lower（関数結果 >1 はフォールバック） | E26 | 3 |
| A25 | 早期 return + 到達不能 | (i32)→i32 | if 内 return + 後続 | 任意領域 Return、到達不能伝播 | E27 | 3 |
| A26 | 状態 join（if 両枝で local.set） | (i32)→i32 | if 両枝＋join | If out の状態部分で写像更新 | E28 | 3 |
| A27 | i32 二項算術（add/sub/mul/and/or/xor） | (i32,i32)→i32 | 各 op | Builder/Verifier/dump/生成式 | 4 |
| A28 | i32/i64 div/rem（MIN 境界） | (i32,i32)→i32 等 | div_s/u, rem_s/u | trap ガード・`rem_s(MIN,-1)=0` | 4 |
| A29 | i32/i64 比較（signed/unsigned） | 同型→i32 | eq/ne/lt_s..ge_u | `@rt.b2i(<cmp>)`、unsigned は reinterpret | 4 |
| A30 | シフト/回転（量 32/64） | (i32,i32)→i32 等 | shl/shr_s/shr_u/rotl/rotr | rt ヘルパ、量 mod 幅 | 4 |
| A31 | clz/ctz/popcnt/eqz | 同型→i32 | 全 8 種 | rt ヘルパ / `!= 0` | 4 |
| A32 | wrap / extend_i32 | i64→i32 / i32→i64 | wrap_i64, extend_i32_s/u | `to_int()`/`to_int64()`/uint64 経由 | 4 |
| A33 | 符号拡張 extend8/16/32_s | i32/i64→同型 | 5 種 | rt ヘルパ、ビット保持 | 4 |
| A34 | i64.const（全ビット） | —→i64 | `-1`, MIN, MAX | `L` 接尾辞・負値括弧規則 | 4 |
| A35 | div/rem の符号・切り捨て | (i32,i32)→i32 | 負値の組合せ | Legacy と同一結果 | 4 |
| A36 | シフト量 0/幅/幅+1 | (i64,i64)→i64 | shl 等 | mod 64 の確認 | 4 |
| A37 | 比較結果の 0/1 マスク | (i64,i64)→i32 | lt_u 等 | 0/1 を返す | 4 |
| A38 | 二項演算の統計件数 | 複数 op | `ssa_op_counts` | op 名と件数 | 4 |
| A39 | i64 算術のラップ | (i64,i64)→i64 | add/mul | 2^64 ラップ | 4 |
| A40 | 算術 + 構造制御の混在 | block 内で div | `block` + div | 効果順序・trap | 4 |
| A50 | f32/f64 の二項・単項・比較の混在 | f32,f64→i32 | 特殊 | 全 64 命令の dump/生成式を固定（A50-A52） | dump/生成 golden、A50 | 6 |
| A51 | 変換 22（convert/trunc/demote/promote/reinterpret） | i32,i64,f32,f64→i32/i64/f32/f64 | 特殊 | trunc は未使用でも trap 保持（`let _ = ...`） | dump/生成 golden、A51 | 6 |
| A52 | kitchen-sink 1 関数（64 命令） | i32,i64,f32,f64→i64 | 特殊 | SSA strict/Legacy 両方成功・統計 64 mnemonic・式正規化一致・rt 全ファイル一致 | A52 | 6 |
| A53 | float 不適格（trunc_sat）の非 strict フォールバック | —→— | 特殊 | `ssa_fallback_reasons=[("i32.trunc_sat_f32_s@5",1)]`、生成物は Legacy 一致 | A53 | 6 |
| A60 | load 14 の IR/dump/生成 golden | memory 1 page | 特殊 | offset/align/型、load8_s/u の別メソッド | A60 | 7 |
| A61 | store 9 の生成 golden | memory 1 page | 特殊 | sub-width truncate・未使用 store 非削除・addr→val 順 | A61 | 7 |
| A62 | load→store→load の順序 | memory 1 page | 特殊 | pos/生成順、簡約 r01-r05 全 ON でも不変 | A62 | 7 |
| A63 | memory ゲーティング | 特殊 | 特殊 | memory64/multi/absent/import の理由、size/grow は従来 fallback | A63 | 7 |
| A64 | S3a v128.load/store の IR/dump/生成/rt golden | memory 1 page | 特殊 | `check_v128` 経由・`let _` 未使用 load・store 保持・chunk @simd | A64 | 8 |
| A65 | S3a memory ゲーティング | 特殊 | 特殊 | memory64/multi/absent は Phase 7 と同じ理由・非 strict も明示エラー | A65 | 8 |
| A66 | S3b 拡張 load 6・splat 4・zero 2 の dump/生成/rt/統計 golden | memory 1 page | 特殊 | `check_bytes` 幅 8/1/2/4/8、`@simd` import、`check_v128` 残存 | A66 | 9 |
| A67 | S3b lane load/store 8 の golden | memory 1 page | 特殊 | dump/生成・addr→vec 順・未使用 trap 保持・lane 範囲負例 | A67 | 9 |
| A68 | S3b ゲーティング | 特殊 | 特殊 | memory64/multi/absent、Legacy 20 mnemonic の明示エラー、import memory 適格 | A68 | 9 |
| A69 | v128 block 結果 + br 0、if then/else 結果 | 特殊 | 特殊 | strict SSA、dump/生成 `V128` slot、`type:v128` ゲート撤廃 | A69 | 10 |
| A70 | v128 loop param/result + br_if backedge | 特殊 | 特殊 | strict SSA、パラメータ/結果 slot・backedge 運搬 | A70 | 10 |
| A71 | S4a 論理 5（not/and/andnot/or/bitselect）golden | 特殊 | 特殊 | dump/生成 golden・統計 | A71 | 10 |
| A72 | S4a i8x16.shuffle 16 lane 即値 golden | 特殊 | 特殊 | 境界 lane 0/15/16/31、dump/生成 | A72 | 10 |
| A73 | S4a i8x16.swizzle + decode 負例 | 特殊 | 特殊 | lane 32/255・16B 欠落・Legacy 7 mnemonic | A73 | 10 |
| A74 | S4b 単項 3 + 二項 11 golden | 特殊 | 特殊 | dump/生成 golden（実 API 名）・統計 | A74 | 10 |
| A75 | S4b shift 3 golden・型検査 | 特殊 | 特殊 | [v128,i32] 順、`@simd.i8x16_shl(v, s)`、マスクなし | A75 | 10 |
| A76 | S4b decode 負例・Legacy 17 mnemonic | 特殊 | 特殊 | 未実装 subopcode・17 命令の明示エラー・ゲーティング | A76 | 10 |
| A77 | S4c i8x16/i16x8 比較 20 命令 golden | 特殊 | 特殊 | dump/生成 golden、V128 マスク戻り（int 化なし） | A77 | 10 |
| A78 | S4c i32x4 10 + i64x2 6 比較 golden | 特殊 | 特殊 | dump/生成 golden、V128 戻り直接 | A78 | 10 |
| A79 | S4c decode 負例・Legacy 36 mnemonic・DCE | 特殊 | 特殊 | 未実装 subopcode、36 明示エラー、未使用比較の DCE | A79 | 10 |
| A80 | S4d 単項 2 + 二項 13 golden | 特殊 | 特殊 | dump/生成 golden（q15mulr_sat_s 含む）・統計 | A80 | 10 |
| A81 | S4d shift 3 golden・型検査 | 特殊 | 特殊 | `@simd.i16x8_shl(v, s)`、マスクなし、i8x16 golden 不変 | A81 | 10 |
| A82 | S4d decode 負例・Legacy 18 mnemonic・DCE | 特殊 | 特殊 | 未実装 subopcode、18 明示エラー、未使用 DCE | A82 | 10 |
| A83 | S4e i32x4 12 命令 golden | 特殊 | 特殊 | dump/生成 golden、shift 型検査、`& 31` なし | A83 | 10 |
| A84 | S4e i64x2 8 命令 golden（i64 定数描画含む） | 特殊 | 特殊 | dump/生成 golden、`& 63` なし | A84 | 10 |
| A85 | S4e decode 負例・Legacy 20 mnemonic・DCE | 特殊 | 特殊 | 未実装 subopcode、20 明示エラー、未使用 DCE | A85 | 10 |
| A86 | S4f narrow 4 + extend 12 golden | 特殊 | 特殊 | dump/生成 golden（実 API 名）・統計 | A86 | 10 |
| A87 | S4f extmul 12 + extadd_pairwise 4 + dot 1 golden | 特殊 | 特殊 | dump/生成 golden・統計 | A87 | 10 |
| A88 | S4f decode 負例・Legacy 33 mnemonic・DCE | 特殊 | 特殊 | 未実装 subopcode、33 明示エラー、未使用 DCE | A88 | 10 |
| A89 | S5a arith 22 命令 golden | 特殊 | 特殊 | dump/生成 golden（f32x4/f64x2）・統計 | A89 | 10 |
| A90 | S5a rounding 8 + splat 2 + lane 4 golden | 特殊 | 特殊 | float リテラル、replace_lane `(v, x, lane)` 順 | A90 | 10 |
| A91 | S5a decode 負例・Legacy 36 mnemonic・DCE・R01-R05 非対象 | 特殊 | 特殊 | lane 範囲、36 明示エラー、float SIMD を簡約しない | A91 | 10 |
| A92 | S5b float 比較 12 命令 golden | 特殊 | 特殊 | dump/生成 golden、V128 マスク戻り（int 化なし） | A92 | 10 |
| A93 | S5b 変換 10 命令 golden | 特殊 | 特殊 | demote/promote/convert/trunc_sat の dump/生成 | A93 | 10 |
| A94 | S5b decode 負例・Legacy 22 mnemonic・DCE・R01-R05 非対象 | 特殊 | 特殊 | 未割当 gap/relaxed SIMD 256、22 明示エラー | A94 | 10 |
| A95 | Phase 7-global scalar global get/set golden | 特殊 | 特殊 | i32/i64/f32/f64、不変・可変、順序、strict SSA | A95 | 11 |
| A96 | Phase 7-global v128 global golden | 特殊 | 特殊 | v128.const 初期化、get/set、SIMD 演算、export、DCE | A96 | 11 |
| A97 | Phase 7-global 不適格・拒否（imported/ref 型は Phase 7-ref で適格） | 特殊 | 特殊 | imported global・ref global は SSA 適格、immutable set 拒否、Legacy エラー | A97 | 11 |
| A98 | Phase 7-call 直接 call golden（5 型・多値結果・再帰） | 特殊 | 特殊 | `f_N(rt, args...)`（同一 chunk・非 override。cross-chunk/override は `(rt.fn_sig_K[S])`）、dump、strict/非 strict/SsaOff | A98 | 12 |
| A99 | Phase 7-call 効果・順序・DCE 非削除 | 特殊 | 特殊 | 引数評価順、未使用結果保持、R01-R05 非書換え | A99 | 12 |
| A100 | Phase 7-call 不適格・拒否（imported/ref/多値は後続 Phase で適格） | 特殊 | 特殊 | imported call・ref 型・多値結果は SSA 適格、v128 no-fallback、Legacy 不変 | A100 | 12 |
| A101 | Phase 7-indirect call_indirect golden | 特殊 | 特殊 | 5 型・多値結果対応・v128、dump/生成 golden、table+elem 宣言 | A101 | 14 |
| A102 | Phase 7-indirect 効果・順序・DCE 非削除 | 特殊 | 特殊 | index/args 順序、未使用結果保持、R01-R05 非書換え | A102 | 14 |
| A103 | Phase 7-indirect 不適格・拒否 | 特殊 | 特殊 | 範囲外 table/type・table 無し・非 funcref table は不適格、ref/imported table/多値は適格 | A103 | 14 |
| A104 | Phase 7-validation 未使用関数の DCE 前検証 | 特殊 | 特殊 | 未使用・未 export 関数の型不正/スタック不足を拒否、有効な未使用関数は DCE | A104 | 15 |
| A105 | Phase 7-validation 関数末 extra stack | 特殊 | 特殊 | 関数末の余分スタック拒否、return 余剰は許容 | A105 | 15 |
| A106 | Phase 7-validation alignment | 特殊 | 特殊 | 全 45 memory kind の natural/超過 alignment、入れ子・到達不能 | A106 | 15 |
| A107 | Phase 7-validation unknown local | 特殊 | 特殊 | 非 strict/SsaOff の unknown local 拒否、strict の既存契約 | A107 | 15 |
| A108 | S7b `rt.mem.data` ローカル束縛 | 特殊 | 特殊 | v128 メモリの immutable 束縛、call/call_indirect/memory.grow 後の再読込、非含有関数不変 | A108 | 15 |
| A109 | Phase 7-bulk memory.size/grow・bulk memory | 特殊 | 特殊 | 6 命令の dump/codegen、memory 0 固定、grow 再読込、範囲外 data.drop | A109 | 15 |

A10 の特殊形:

```
sections = [(1, T), (3, [2, 0, 1]), (7, [1, 1, 0x66, 0, 0]), (10, C)]
T = [2, 0x60, 0, 1, 0x7f, 0x60, 1, 0x7f, 1, 0x7f]        // type0: ()->i32, type1: (i32)->i32
body0 = [0x00, 0x41, 0x2a, 0x0b]                          // f_0: 42
body1 = [0x00, 0x20, 0x00, 0x0b]                          // f_1: local.get 0（未 export）
C = [2, 4, 0x00, 0x41, 0x2a, 0x0b, 4, 0x00, 0x20, 0x00, 0x0b]
```

- A10 は `enable_dce` の on/off を 1 つの fixture の 2 変種として持つ。DCE on で `num_dropped_funcs=1`、`ssa_functions=1`、生成 `chunk_000/funcs.mbt` に `pub fn f_0` のみ。DCE off では `f_0` と `f_1` の 2 関数。
- A08/A09 の「捨てる」期待は **IR に現れない**ことの assert（Builder が構築しない、§5.5）。Verifier は通ること。

## 4. B. Builder 負例とモード判定

B-1 は `ssa_build` が `Err(BuildError)` を返すこと（panic・無限ループ・不正 IR の握り潰しをしない）。テストは `try` で捕捉し code を assert する。入力 Wasm は Wasm 仕様上は不正であり、Node オラクルとは比較しない（差分テストの対象外）。

| ID | 目的 | params→results | body 配列 | 期待結果 | Phase |
|---|---|---|---|---|---|
| B01 | スタック不足 | —→i32 | `[0x00, 0x6a, 0x0b]` | `E_SSA_BUILD_STACK_UNDERFLOW`（pos=0） | 1 |
| B02 | 型不一致（2 変種） | —→i32 | (a) `[0x00, 0x41, 0x01, 0x42, 0x02, 0x6a, 0x0b]` (b) `[0x00, 0x42, 0x01, 0x0b]` | (a)(b) とも Builder の `E_SSA_BUILD_TYPE_MISMATCH`（Phase 4 で i64.const が Builder 到達可能になったため、事前判定ではなく Builder 負例） | 4 |
| B03 | 分岐深さ範囲外 | —→i32 | `[0x00, 0x02, 0x40, 0x0c, 0x02, 0x0b, 0x41, 0x2a, 0x0b]` | `E_SSA_BUILD_BAD_BRANCH`（block 1 段 + 関数ラベル 1 段の有効深さ 1 に対し `br 2`） | 2 |
| B04 | 非パラメータ `local.get`（Phase 1 適格性で不適格） | —→i32 | `[0x00, 0x20, 0x05, 0x0b]` | Phase 1 は事前判定で不適格: 非 strict は理由 `local.get@0`（命令位置は 0 始まり）でフォールバック、strict は TranspileError。Builder の `E_SSA_BUILD_BAD_LOCAL` は Phase 2 以降 | 1（適格性として） |
| B05 | return arity（(a) 余剰スタックは仕様どおり破棄、(b) underflow） | —→i32 | (a) `[0x00, 0x41, 0x01, 0x41, 0x02, 0x0f, 0x0b]` (b) `[0x00, 0x0f, 0x0b]` | (a) 成功: トップの `2` を返す（`return` は余剰スタックを破棄してよい）。(b) `E_SSA_BUILD_RET_ARITY`（文言に `underflow` を含む） | 1 |

- B03 は Phase 2（Builder が `block`/`br` を実装後）。Phase 1 では同じ Wasm が事前判定 `ssa_supported` で未対応扱いになり Legacy 出力へフォールバックする（B06 と同じ経路）ため、Builder の負例としては実行できない。**Phase 1 で Inspector/Builder に「深さ検査だけ先行実装」するなら B03 を Phase 1 へ前倒しできる**（§9-1 と同根）。

B-2（エラーではなくモード判定。すべて `TranspileConfig` の新フィールドで駆動）:

| ID | 目的 | 入力 | 設定 | 期待結果 | Phase |
|---|---|---|---|---|---|
| B06 | 未対応命令（`f32.const`）→ 関数単位フォールバック | params —→i32, body に `f32.const`（rem は Phase 4 で対応済み） | `SsaOptions{ mode: SsaOn }`（非 strict） | `transpile` 成功。`ssa_functions=0`, `ssa_fallback_functions=1`, `ssa_fallback_reasons` に `f32.const@<dfs idx>` が 1。生成ファイルは Legacy と全一致 | 4 |
| B07 | strict モードで不適格関数はエラー（フォールバック禁止） | B06 と同一 | `SsaOptions{ mode: SsaOn, strict: true }` | `TranspileError` を raise。メッセージに `strict SSA`・`f32.const@<dfs idx>` を含む（`E_SSA_*` 接頭辞は Verifier エラー専用）。出力パッケージは書かれない | 4 |
| B08 | 未対応命令の報告は最初の 1 個のみ | params —→i32, body `[0x00, 0x41, 0x07, 0x41, 0x02, 0x6d, 0x41, 0x02, 0x6f, 0x0b]`（rem_s のみ） | `SsaOptions{ mode: SsaOn }` | `ssa_fallback_reasons` は最初の 1 個（`f32.const@<idx>`）のみ。理由マップの件数 1 | 4 |
| B09 | 可変 local を含む関数（Phase 2a で SSA 適格） | params i32→i32、local 1 個 i32、body `[0x01, 0x01, 0x7f, 0x20, 0x00, 0x21, 0x01, 0x20, 0x01, 0x0b]` | `SsaOptions{ mode: SsaOn }` | `ssa_functions=1`, fallback 0。dump に `init l1 -> ...`/`local.set`/`local.get`、生成コードに `let mut l_1`。strict も成功 | 2a |
| B10 | f32 identity（型で不適格） | f32→f32 | `[0x00, 0x20, 0x00, 0x0b]` | 非 strict: 理由 `type:f32` でフォールバック。strict: TranspileError。Phase 1 の型は i32/i64 のみ | 1 |
| B11 | 多値結果（Phase 7-multi で適格） | i32→(i32,i32) | `[0x00, 0x20, 0x00, 0x20, 0x00, 0x0b]` | strict/非 strict とも SSA で `-> (Int, Int)` と `return (p_0, p_0)` を生成 | 1→7-multi |
| B12 | v128 identity（S2 以降は SSA 適格） | v128→v128 | `[0x00, 0x20, 0x00, 0x0b]` | strict SSA: 成功（v128 signature）。Legacy: 明示 TranspileError（`SIMD requires --ssa=on: ...`）。Phase 1 時点は `type:v128` fallback だった | 1→S2 |
| B13 | 可変 local の適格性（型） | 宣言 local f32 を含む関数 | `SsaOptions{ mode: SsaOn }` | 非 strict: 理由 `type:f32` でフォールバック。strict: TranspileError（lower の対応型は i32/i64 のみ） | 2a |
| B14 | 構造命令 `block` は Phase 3 で SSA 適格 | block を含む関数 | `SsaOptions{ mode: SsaOn }` | `ssa_functions=1`、fallback 0。block の構造 dump/生成コードが出力される | 3 |
| B15 | 同上 strict も成功 | 同上 | `SsaOptions{ mode: SsaOn, strict: true }` | 成功（TranspileError にならない） | 3 |
| B16 | 構造命令 + 未対応命令の混在 | block 内に `f32.const` | `SsaOptions{ mode: SsaOn }` | 理由 `f32.const@<dfs index>` で関数単位フォールバック | 4 |
| B17 | 多値関数結果は Phase 7-multi で解放 | 結果 2 値の関数 | `SsaOptions{ mode: SsaOn }` | SSA 適格。`parse_chunk_funcs` が括弧付きタプル戻り型を再パースできる | 4→7-multi |
| B18 | 到達不能な float 命令は理由にしない | `return` 後の `f32.const` | `SsaOptions{ mode: SsaOn }` | 走査打ち切りにより SSA 適格（Phase 4 の適格性規則） | 4 |
| B19 | i64.const の適格化（Phase 4） | —→i64 | `SsaOptions{ mode: SsaOn }` | `ssa_functions=1`、dump/生成 `5L` 等 | 4 |
| B20 | float 命令のフォールバック継続 | body に `f32.const` | `SsaOptions{ mode: SsaOn }` | 理由 `f32.const@<idx>` で Legacy フォールバック | 4 |
| B21 | メモリ命令のフォールバック継続 | body に `i32.load` | `SsaOptions{ mode: SsaOn }` | 理由 `i32.load@<idx>`（Phase 7 まで） | 4 |

- B06/B07/B08 は B06 の出力差分（Legacy と全一致）が「フォールバック時に意味論を変えない」ことの検査。`ssa_fallback_reasons` のキー形式は §9-5。
- strict の CLI 経路 `--ssa=on --ssa-strict` は現行 `cmd/main/main.mbt` が `try/catch` で `error:` を印字しても **exit 0** で終わるため、非ゼロ終了の実装が必須（§9-3）。fixture は wbtest の `TranspileError` 検査を主、CLI の非ゼロ終了を従とする。

## 5. C. Verifier 負例（手組み IR）

design §6.4 の 15 項目に一対一対応させ、§6.1 由来の補完 4 項目（C15〜C18）を加える。C01〜C18 の fixture はすべて `verify(f)` が期待コードで失敗すること。C11T は終端欠落（型で表現不能）の扱いを記録する非 fixture 行。IR は §1.2 の記法で構築する。`Func.values` は「保持する型の配列」であり、値の ID と型の対応を明示する。

| ID | §6.4 項目 / §6.1 根拠 | 手組み IR の要点 | 期待コード | Phase |
|---|---|---|---|---|
| C01 | 未定義値の使用（§6.4-1、§6.1.1） | Func{params:[i32], results:[i32], values:[i32,i32]}、body ops=`[Const(v1, 1)]`、term=`Yield([v9])`（v9 は values 範囲外） | `E_SSA_UNDEF_VALUE` | 1 |
| C02 | 型不一致（§6.4-2、§6.1.2） | values=[i32,i64,i32]、body ops=`[Bin(I32Add : v0, v1 -> v2)]`（v0=i32, v1=i64） | `E_SSA_TYPE_MISMATCH` | 1 |
| C03 | 二重定義（§6.4-3、§6.1.2） | values=[i32]、ops=`[Const(v0, 1), Const(v0, 2)]`、term=`Yield([v0])` | `E_SSA_DUP_DEF` | 1 |
| C04 | 先行定義前の使用（§6.4-4、§6.1.1） | values=[i32,i32,i32]（v0=param, v1,v2）、ops=`[Bin(I32Add : v0, v2 -> v1), Const(v2, 1)]`、term=`Yield([v1])` | `E_SSA_USE_BEFORE_DEF` | 1 |
| C05 | スコープ外参照（§6.4-5、§6.1.1） | body ops=`[Block(entry=[], R1(label=L0, ops=[Const(v2,42)], term=Yield([v2])), out=[v1]), Bin(I32Add : v0, v2 -> v3)]`、term=`Yield([v3])`。v2 は子領域 R1 の中 | `E_SSA_OUT_OF_SCOPE` | 2 |
| C06 | 不正な分岐深さ/ラベル（§6.4-6、§6.1.4） | Func{params:[i32], results:[i32]}、body term=`Br(L0, [v0])`。どの領域も `label=L0` を持たない（関数本体は label=none） | `E_SSA_BAD_LABEL` | 1 |
| C07 | 分岐引数の個数不一致（§6.4-7、§6.1.4） | 外側 block R1(label=L0, results=[i32,i32]) の内側 R2 の term=`Br(L0, [v0])`（1 個 ≠ 2 個） | `E_SSA_BR_ARITY` | 2 |
| C08 | 分岐引数の型不一致（§6.4-8、§6.1.4） | 外側 block R1(label=L0, results=[i32]) の内側 term=`Br(L0, [v_i64])` | `E_SSA_BR_TYPE` | 2 |
| C09 | br_table ターゲット間の型不一致（§6.4-9、§6.1.4） | 二重 block: L0(results=[i32]) と L1(results=[i64]) を作り、内側 term=`BrTable(v_idx, [L1, L0], [v_i64])`。型列が i64 と i32 で不一致 | `E_SSA_BRTABLE_TYPE` | 2 |
| C10 | If 両枝の結果不一致（§6.4-10、§6.1.3） | ops=`[If(v0, entry=[], R_t(label=L1, results=[i32], term=Yield([v1])), R_e(label=L2, results=[i64], term=Yield([v2])), out=[v3])]` | `E_SSA_IF_ARM` | 2 |
| C11 | Yield の arity 不一致（§6.4-12、§6.1.5） | Func results=[i32,i32]、body results=[i32,i32]、term=`Yield([v0])` | `E_SSA_YIELD_ARITY` | 1 |
| C11T | 終端欠落（§6.4-11） | `Region.term` は非オプショナルの型フィールドであり、**型で表現不能**（コンパイル時制約）。Wasm 側の `end` 欠落は既存 `DecodeError`（EOF）で、Builder 終端合成前に必ず終端が付く。**Builder 側のエラーで検査する**（Builder API が領域を閉じずに返す内部不変条件違反として `E_SSA_BUILD_TERM_MISSING` を防御的に持つ）。代表ケースは C11 | （表現不能。C11 で代表） | — |
| C12 | 関数結果 arity 不一致（§6.4-13、§6.1.6） | Func results=[i32]、body term=`Return([v0, v1])`（2 個） | `E_SSA_RET_ARITY` | 1 |
| C13 | 状態 arity 不一致（§6.4-14、§6.1.14） | **規約 (a) で確定**（design §15-13）。関数本体は状態を持たない。`Block`/`Loop`/`If` の領域で `mutable_locals` に対し状態 params/results を 1 個不足させた IR → `E_SSA_STATE_ARITY`。状態部分の型を mutable_local と違える変種 → `E_SSA_STATE_TYPE` | `E_SSA_STATE_ARITY` / `E_SSA_STATE_TYPE` | 1 |
| C14 | 効果順序逆転（§6.4-15、§6.2） | control も効果順序の対象（design §6.2）。外側領域の `Block` op の pos より小さい pos の `BrIf` を内側領域に置く（DFS 順で pos 逆転）。Phase 1 の型に構造 op があるため実装可能 | `E_SSA_EFFECT_ORDER` | 1 |
| C15 | Block 入口引数と領域 params の不一致（§6.1.3 補完） | ops=`[Block(entry=[v0], R1(label=L0, params=[i32,i32], results=[], term=Yield([])), out=[])]` | `E_SSA_BLOCK_INPUT` | 2 |
| C16 | 分岐先が子孫ラベル（§6.1.4 補完） | 親領域から子領域の label へ `Br`（子孫は不可）。※自己ラベルは正例 P01/P02 を参照 | `E_SSA_BAD_LABEL` | 1 |
| C17 | mutable_locals の昇順・一意違反（§6.1.7 補完） | Func{params:[i32,i32], results:[], mutable_locals:[1,0]}、body results=[]、term=Yield([]) | `E_SSA_STATE_ORDER` | 1 |
| C18 | loop 自己ラベル分岐の引数型不一致（§4.2、§6.1.4 補完） | loop R1(label=L0, params=[i32], results=[i32]) の内側 term=`Br(L0, [v_i64])`（loop 自己ラベルは continue として合法だが引数型が違う） | `E_SSA_BR_TYPE` | 1 |
| C19 | Block の出力 arity/型が領域 results と不一致（P2-05） | `Block(entry=[], R1(results=[i32]), out=[])` | `E_SSA_BLOCK_OUT` | 1 |
| C20 | `value_param_count`/`value_result_count` の不整合（P2-05） | `Region{params=[i32,i32], value_param_count=1, mutable_locals=[]}`（1+0≠2） | `E_SSA_STATE_LAYOUT` | 1 |
| C21 | If cond が i32 でない（P2-05） | `If(v_i64, ...)` | `E_SSA_TYPE_MISMATCH` | 1 |
| C22 | BrIf の引数型不一致（P2-05） | block R1(results=[i32]) の内側 op `BrIf(L0, [v_i64])` | `E_SSA_BR_TYPE` | 1 |
| C23 | ネスト位置での Return arity 不一致（P1-02） | `If` の then 枝の term=`Return([v_i32])`、Func.results=[i64,i64] | `E_SSA_RET_ARITY` | 1 |
| C24 | `param_values` の型不一致（P1-04） | Region{params=[i32], param_values=[v_i64]} | `E_SSA_PARAM_TYPE` | 1 |

- C09/C10/C15/C16/C18-C24 は OpKind の `Block`/`Loop`/`If`/`BrIf`/`BrTable` が型として存在する必要がある（design §15-1 で Phase 1 に確定）。
- C13 は規約 (a)（design §15-13）で確定。
- すべての C fixture は Verifier のみを通し、Builder を通さない。`values` 配列と `ValueId` の整合は手で作る（テストヘルパ `mk_func` を fixture ファイル内に定義）。

### 5.1 正常系の構造 fixture（Phase 1、Verifier 0 エラー）

| ID | 目的 | 手組み IR の要点 | 検査 |
|---|---|---|---|
| P01 | Block 自己ラベル Br（脱出） | `Block(entry=[], R(label=L0, results=[i32], ops=[Const(v1,7)], term=Br(L0,[v1])), out=[v2])`、body term=`Yield([v2])` | Verifier 0、dump に `br L0` が出る |
| P02 | Loop 自己ラベル Br（continue） | `Loop(entry=[v_in], R(label=L1, params=[i32], param_values=[v_p], results=[], ops=[BrIf(v_cond, Label(L1), [v_x])], term=Yield([])), out=[])`（entry と params の個数・型を一致させる） | Verifier 0 |
| P03 | 関数ラベルへの br_if（条件付き return） | body ops=`[BrIf(v_cond, Function, [v_res])]`、term=`Yield([v_fall])` | Verifier 0 |
| P04 | 関数ラベルを含む br_table | `BrTable(v_idx, [Label(L0), Function], [v_res])`（L0 と Function の型列一致） | Verifier 0 |
| P05 | ネストした return（If の else 枝） | `If` の then 枝 term=`Yield([v_i32])`、else 枝 term=`Return([v_i64])`、Func.results=[i64]、If results=[i32] | Verifier 0（Return した枝は結果を渡さない） |

## 6. D. golden / dump 決定性

### 6.1 dump スキーマ v1（design §7.4 で確定・Phase 1 実装で凍結）

正は design §7.4。Phase 1 の平坦関数では次の形式を凍結する（2 スペースインデント、LF、末尾改行 1 個）:

```text
// func #<fidx> <mbt_name>
func params=[<types>] results=[<types>] locals=[<types>]
  v0: param : <ty>
  v2 = i32.add v0, v1 : i32
  v3 = const 42 : i32
  yield v3
```

- `local.get`（不変）は IR に現れないため行が無い。合成 zero-init は `  init v<id> = const <lit> : <ty>`（design §4.4）。
- 関数本体の通常出口は `yield <args>`、明示 return は `return <args>`、`unreachable` は `unreachable`。
- 構造 op の入れ子行（`op pos=N block entry=[..] out=[..]` の後に深さ +1 の `region label=L<n> ...`）は
  v1 文法に含むが、Phase 1 の golden は平坦関数のみ。
- スキーマの行の意味を変える変更は v2 として独立 PR。行の追加のみは v1 の範囲。

### 6.2 golden（Phase 1 で固定する期待文字列）

D02（A02 = i32.const 42）:

```text
// func #0 f_0
func params=[] results=[i32] locals=[]
  v0 = const 42 : i32
  yield v0
```

D03（A03 = i32.add）:

```text
// func #0 f_0
func params=[i32, i32] results=[i32] locals=[]
  v0: param : i32
  v1: param : i32
  v2 = i32.add v0, v1 : i32
  yield v2
```

D04（A05 = 早期 return + 到達不能コード破棄。pos=4 の `i32.const 42` が出ないことが要点）:

```text
// func #0 f_0
func params=[i32] results=[i32] locals=[]
  v0: param : i32
  v1 = const 1 : i32
  v2 = i32.add v0, v1 : i32
  return v2
```

D05（A08 = unreachable 後の破棄）:

```text
// func #0 f_0
func params=[] results=[i32] locals=[]
  unreachable
```

### 6.3 決定性・golden fixture

| ID | 目的 | 入力 | 期待結果 | 検査 | Phase |
|---|---|---|---|---|---|
| D01 | 同一 Wasm から 2 回構築して dump 一致 | A03 | `dump(build(bytes)) == dump(build(bytes))`（文字列完全一致） | Root wbtest（`ssa_fixtures_wbtest.mbt`） | 1 |
| D02 | const の golden | A02 | 上記 D02 の文字列と完全一致 | Root wbtest の golden assert | 1 |
| D03 | add の golden（pos と値 ID） | A03 | 上記 D03 | Root wbtest の golden assert | 1 |
| D04 | 早期 return と pos スキップ | A05 | 上記 D04（pos=4 が無い） | Root wbtest の golden assert | 1 |
| D05 | unreachable term の golden | A08 | 上記 D05 | Root wbtest の golden assert | 1 |
| D06 | 複数関数と DCE の dump 順序 | A10 | DCE on: `func #0` のみ。DCE off: `func #0` → `func #1` の昇順、func #1 は `params=[i32] ... yield v0`（ops なし） | Root wbtest の dump assert | 1 |
| D07 | `--dump-ssa` のファイル決定性 | A03 を `moon run cmd/main` で 2 回（別 cwd）生成 | 2 ファイル byte 一致、絶対パス・時刻を含まない、末尾改行 1 個、LF のみ | CLI 実行 + 文字列 assert | 1 |
| D08 | 生成パッケージの決定性（dump 以外） | A03 と A10 を `SsaOff`/`SsaOn` で 2 回 `transpile` | `out.files` の (path, content) が全一致。`data_bin` の有無も一致 | wbtest | 1 |

- D02〜D06 の golden は Phase 1 PR で「期待値の変更」ではなく**新規 golden の凍結**として追加する。以後の変更はスキーマ版（v2 等）として扱う（§1.8 と整合）。
- D07 の CLI 形は Phase 1 実装に合わせて確定: 例 `moon run cmd/main -- --ssa=on --dump-ssa out/main.ssa in.wasm out/gen`。オプション名は design §9 の `--dump-ssa` をそのまま使う。

## 7. E. e2e（strict SSA → native 生成 → 実行 → 期待値比較）

### 7.1 実行契約

1. fixture の Wasm を `SsaOptions{ mode: SsaOn, strict: true }` で `transpile`。`ssa_functions` が対象関数数と一致し、`ssa_fallback_functions=0` を assert（strict の断言、design §9）。
   例外: **E04/E05（i64.const。A11/A12 は Phase 2/4 の不適格入力）と E10-fallback は §9.1 の fallback モード**
   （`strict: false`）で実行し、`ssa_fallback_functions=1` と理由キーを assert する。strict の断言は
   E01/E02/E03/E06/E07/E08/E09 と E10-strict に適用する。
2. 生成パッケージに runner を 1 つ追加し、`moon build --target native --release runner` → 実行。
3. runner は生成された boot API（`@boot.Module::new()`、export 名呼び出し）を使う。**生成関数名は `f_<wasm_func_index>`（例 `f_0`）、引数名は `p_0`, `p_1`、シグネチャは `pub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int`**（design §8.1、`emitter_func.mbt` の命名）。
4. 実行結果の正規化（`tools/roundtrip` の既存規約をそのまま使う）:
   - i32: `OK:i32:0x` + 8 桁小文字 hex（符号なしビット）
   - i64: `OK:i64:0x` + 16 桁小文字 hex（符号なしビット）
   - 0 戻り: `OK:void`（既存オラクルの `void` と一致。roundtrip runner は未対応なので e2e 側の拡張）
   - trap: プロセス非ゼロ終了。stderr に `wasm trap: unreachable` 等。実行時の分類は既存 `classify_mbt_runtime` と同一（`trap:unreachable` 等）
5. 期待値は Node engine オラクル（既存 `run_node_engine_single` の script、引数 spec `i32:0x..` / `i64:0x..`、値形式 `i32:0x%08x` / `i64:0x%016x` / `void`、trap は `trap:unreachable`）から取得し、runner 出力と完全一致を assert。静的な期待値も fixture に固定する（オラクルは独立性の担保で毎回比較）。
6. 各 fixture は 1 生成パッケージ・native のみ・1 回実行。trap fixture はプロセスが落ちるため個別パッケージ（後述）。
7. 実行コマンド（Phase 1 の想定）:
   - `moon run --target native tools/ssa_e2e -- --oracle engine`
   - 失敗時は非ゼロ終了し、`PASS/FAIL <ID>: expected=... actual=...` を出力。

### 7.2 e2e fixture

| ID | 目的 | 入力 Wasm（A 参照） | 引数 | 期待 stdout / 動作 | Phase |
|---|---|---|---|---|---|
| E01 | strict SSA の最小 add 実行 | A03 | `i32:0x00000005, i32:0x00000007` | `OK:i32:0x0000000c` | 1 |
| E02 | i32.const 42 | A02 | なし | `OK:i32:0x0000002a` | 1 |
| E03 | mul/add 組み合わせ | A07 | `i32:0x00000005` | `OK:i32:0x00000020`（=5*5+7=32） | 1 |
| E04 | i64.const の下位ビット（非 strict フォールバック実行） | A11 | なし | `OK:i64:0x0000000000000005` | 1（ゲーティング経由） |
| E05 | i64.const -1 のビット保持 | A12 | なし | `OK:i64:0xffffffffffffffff` | 1 |
| E06 | 0 引数・0 戻り | A06 | なし | `OK:void`、生成関数は `-> Unit` | 1 |
| E07 | 引数 identity | A01 | `i32:0x0000002a` | `OK:i32:0x0000002a` | 1 |
| E08 | 早期 return と到達不能コード | A05 | `i32:0x00000005` | `OK:i32:0x00000006` | 1 |
| E09 | unreachable trap | A08 | なし | exit≠0、stderr に `wasm trap: unreachable`、stdout に `OK:` なし。オラクル `trap:unreachable` | 1 |
| E10 | strict フォールバック禁止 + 非 strict フォールバック | B06 の rem_s モジュール | なし | strict: `strict SSA: function #0 is not eligible: i32.rem_s@2` で失敗・出力空。非 strict: `ssa_fallback_functions=1`、生成物は Legacy と一致、runner `OK:i32:0x00000001`（7%2=1） | 2a |

- E01/E02/E03/E06/E07/E08/E09 は先に `ssa_functions=1` / `ssa_fallback_functions=0` を assert してから実行（「strict SSA で生成されたこと」の検査）。E04/E05 は §9.1 の fallback モードで `ssa_fallback_functions=1` を assert する。
- E10 は strict 経路と非 strict 経路を 1 fixture の 2 変種として持つ。
- 複数値返却・タプル lower は Phase 1 の範囲外（design §13-3）。Phase 2 で `OK:(i32:.., i32:..)` 形式の追加を検討する（本目録では扱わない）。

| E11 | `local.set`/`local.get` の状態反映 | A13 | `i32:42` | `OK:i32:0x0000002a`（local 1 経由の identity） | 2a |
| E12 | `local.tee` の値と状態 | A14 | `i32:21` | `OK:i32:0x0000002a`（tee 値 + 再 get = 21*2） | 2a |
| E13 | `select`（cond=非 0 で真値） | A15 | `i32:7, i32:9, i32:2` | `OK:i32:0x00000007` | 2a |
| E14 | `i32.div_s`（負値の切り捨て） | A17 | `i32:0xfffffff9(-7), i32:2` | `OK:i32:0xfffffffd`（-3） | 2a |
| E15 | ゼロ除算 trap | A17 変種 | `i32:10`（除数は定数 0） | `trap:divide_by_zero`、exit≠0 | 2a |
| E16 | `i64.div_s`（負値） | A18 | `i64:0xfffffffffffffff9(-7), i64:2` | `OK:i64:0xfffffffffffffffd`（-3） | 2a |
| E17 | `select`（cond=0 で偽値） | A15 変種 | `i32:7, i32:9, i32:0` | `OK:i32:0x00000009` | 2a |
| E18 | `select` は両辺評価（非選択側の div 0 で trap） | A15 変種 | `i32:0` | `trap:divide_by_zero` | 2a |
| E19 | `drop` は trap を消さない | A16 変種 | `i32:10` | `trap:divide_by_zero` | 2a |
| E20 | `i64 select`（非 0 cond） | A15 変種 | `i64:-7, i64:9, i32:1` | `OK:i64:0xfffffffffffffff9` | 2a |
| E21 | 値を返す if（cond 分岐） | A19 変種 | 分岐値 | `OK:i32:...`（両枝を実行確認） | 3 |
| E22 | block break | A20 | — | `OK:i32:0x00000007` | 3 |
| E23 | loop 合計（continue/br_if） | A21 | i32:5 | `OK:i32:0x0000000f` | 3 |
| E24 | br_table dispatch | A22 | i32:1 | 分岐先の値 | 3 |
| E25 | 入れ子構造 | A23 | — | `OK:i32:...` | 3 |
| E26 | 多値ブロック | A24 | — | 多値 block の結果（下流で合成） | 3 |
| E27 | 早期 return + 到達不能 | A25 | i32:1 | `OK:i32:...` | 3 |
| E28 | 可変 local の if 両枝 join | A26 | i32:1 | `OK:i32:...` | 3 |
| E29 | 関数ラベルへの br_if（条件付き return） | A25 変種 | i32:1/0 | 両方の経路 | 3 |
| E30 | br_table で block+function 混在 | A22 変種 | i32:... | `OK:i32:...` | 3 |
| E31 | 同上（関数ラベル側） | — | — | `OK:i32:...` | 3 |
| E32 | i64.const identity（全ビット） | A34 | `i64:-1` | `OK:i64:0xffffffffffffffff` | 4 |
| E33 | i64 add/mul のラップ | A39 | i64 境界値 | `OK:i64:...`（2^64 ラップ） | 4 |
| E34 | i32 div/rem MIN 境界 | A28 | MIN/1, MIN/-1 等 | `OK:i32:...`（rem は 0） | 4 |
| E35 | i64 div/rem 境界（符号付き/なし） | A28/A35 | 高位ビット入力 | `OK:i64:...` | 4 |
| E36 | シフト量 32/64 の mod 幅 | A30/A36 | n=32,64 | `OK:i*:...` | 4 |
| E37 | clz/ctz/popcnt | A31 | 0x00010001 | `OK:i32:0x00000011`（17） | 4 |
| E38 | extend/wrap 連鎖 | A32/A33 | 境界値 | `OK:i32:...` | 4 |
| E39 | 符号比較（signed/unsigned 差） | A29 | MIN 系 | 期待値一致 | 4 |
| E40 | rotl/rotr | A30 | パターン値 | `OK:i64:0x12468acf13579ace` | 4 |
| E41 | SIMD S1（v128.const / v128.xor / i32x4.extract_lane） | A41 相当（S0 inventory） | なし | `OK:i32:0x45454545`（A xor B の lane 3）。strict SSA・生成パッケージ native 実行・engine 一致 | S1 |
| E42 | SIMD S2（v128 引数→local.set/get→`v128.const`→xor→v128 戻り） | A41 相当（S0 inventory） | なし | `OK:i32:0x45454545`（runner が v128 を構築し lane 3 を比較） | S2 |
| E43 | SIMD S2（整数 lane 23 命令のチェックサム） | A41 相当（S0 inventory） | なし | `OK:i64:0x090076e96735a075`（splat/extract/replace/bitmask/any_true/all_true） | S2 |
| E44 | Phase 6 float 演算・比較・rounding・min/max/copysign（NaN/-0 含む） | strict SSA | `i64:0x11064b55cf6928b5`（非 NaN ビット、NaN 種別、-0 ビット） |
| E45 | Phase 6 変換 22・trunc trap | strict SSA | `i64:0x87d44fc8c2d8969e`、trap は `trap:integer_overflow` |
| E46 | Phase 7 memory: load 14 / store 9 の値・幅・符号・LE・offset・非アライン | strict SSA | `i64:0xf54a0c59e1bf25a4` / `i64:0x4e50bf1ad8758743`（engine 一致） |
| E47 | Phase 7 memory: OOB/部分 store 不変/store 順序/未使用 trap | strict SSA | `trap:out_of_bounds`、部分 store は Node の trap 後メモリと静的順序で検証 |
| E48 | S3a v128.load/store（16B LE/offset/非アライン/境界/OOB/trap 保持/順序） | strict SSA | `i64:0x000e7bd6f19773f2` 等、OOB は `trap:out_of_bounds` |
| E49 | S3b SIMD メモリ 20 命令（拡張/splat/zero/lane、境界、部分 lane store 不変） | strict SSA | `i64:0x001fceb03c65322a` 等、trap は `trap:out_of_bounds` |
| E50 | S4 前確認: v128 を block/if/loop で運搬 | strict SSA | `OK:i32:...`（lane 抽出、Node engine 一致） |
| E51 | S4a 7 命令（logic / bitselect / shuffle / swizzle） | strict SSA | `i64:0xffa1c7d3017d4da7` 等（engine 一致） |
| E52 | S4b i8x16 17 命令（単項/加減/飽和/minmax/avgr/shift） | strict SSA | `i64:0xb601ed8156d1c43f` 等（trap なし、engine 一致） |
| E53 | S4c 整数比較 36 命令（s/u 境界、マスク全ビット 1/0） | strict SSA | `i64:0x5fb9a092475458a0` 等（trap なし、engine 一致） |
| E54 | S4d i16x8 18 命令（単項/加減/飽和/mul/minmax/avgr/q15/shift） | strict SSA | `i64:0x8e6b7db4fb541b04` 等（trap なし、engine 一致） |
| E55 | S4e i32x4 12 + i64x2 8 命令（wrap/境界/shift マスク） | strict SSA | `i64:0xeda127cbd5ad1894` 等（trap なし、engine 一致） |
| E56 | S4f narrow/extend/extmul/extadd_pairwise/dot 33 命令 | strict SSA | `i64:0x4992e1208b5ce826` 等（trap なし、engine 一致） |
| E57 | S5a f32x4/f64x2 36 命令（arith/rounding/splat/lane、NaN 性比較） | strict SSA | `i64:0xd17f4d30ce018759` 等（trap なし、engine 一致） |
| E58 | S5b float 比較 12 + 変換 10（NaN 比較・飽和・ゼロ拡張） | strict SSA | `i64:0xb7c805728fee827e` 等（trap なし、engine 一致） |
| E59 | Phase 7-global（scalar/v128 global get/set・初期化・順序） | strict SSA | `i64:0x0002be82482df529` 等（engine 一致） |
| E60 | S6b sNaN quieting・pmin/pmax・neg（±0/NaN ビット保持、4 cases） | strict SSA | `i64:0xe64df822cc58c644` 等（engine 一致） |
| E61 | Phase 7-call（直接 call 9 cases: 5 型・void 順序・global/mem・再帰・引数順・未使用結果・trap 2 種・v128） | strict SSA | `i64:0x41134567ca3bce06` 等（engine 一致） |
| E62 | Phase 7-indirect（call_indirect 9 cases: 正常 5・trap 4） | strict SSA | `i64:0x410b4567ca3bcca0` 等（engine 一致） |
| E63 | S7b メモリ data 束縛と call 後再読込（4 cases: call-free ループ / grow-call / grow-callee / indirect-grow） | strict/fallback SSA | `i32:0x000008ce` / `i64:0xde20d6ad7480ccdd` 等（engine 一致、4 target 一致） |

### 7.2.1 Phase 9 独立パス（S09、ON/OFF/engine 3 者比較）

`tools/ssa_e2e/simplify_cases.mbt` の `S-*` に追加した Phase 9 の 8 ケース（fixture `S09`）。
各ケースは 1 パスだけを ON（`SsaOptions.simplify`）にし、OFF・ON・engine オラクルの 3 者を
比較する。`expected_applied` は ON の `ssa_simplify_applied` を assert し、`rejected` は
不適用理由（`<pass>:<reason>`）をサマリで集計する。`range` ケースは解析のみなので
生成コード・IR は OFF と同一。

| ID | 適用パス | 内容 | 期待 applied | 期待 rejected の主なキー | variants |
|---|---|---|---|---|---|
| S-CONSTPROP-pos | `constprop` | `i64.const 7 * 5` を折り畳み、引数 x（i64.extend_i32_u）を加算 | 1 | `constprop:operand-not-constant` 2 | 5（0/1/0xffffffff/0x80000000/0x12345678） |
| S-CONSTPROP-trap | `constprop` | 定数 `7 / 0` は trap するので折り畳まない | 0 | `constprop:trap-preserved` 1 | 1（trap:divide_by_zero） |
| S-CSE-pos | `cse` | 重複した `i32.add(x,y)` と `i64.extend_i32_u` を統合 | 2 | なし | 6（和のラップ境界） |
| S-CSE-neg | `cse` | 重複した `i32.div_s` は trap し得るので統合しない | 0 | `cse:trap-op` 2 | 4（負値の切り捨て） |
| S-DCE-pos | `dce` | drop された純粋チエーン（drop 2 + 定義 4）を削除、x を返す | 6 | なし | 4 |
| S-DCE-trap | `dce` | drop だけを消し、`x / 0` の trap は保存 | 1 | `dce:kept-trap` 1 | 1（trap:divide_by_zero） |
| S-RANGE-pos | `range` | `x & 0x0f` と `extend_i32_u` の範囲（IR 不変） | 2 | なし | 6（マスク境界） |
| S-RANGE-neg | `range` | 不明な `i64.mul` は範囲を確定できない（IR 不変） | 0 | `range:unbounded` 1 | 5（i64 ラップ乗算） |

- Phase 8 + Phase 9 統合後の e2e 実測（Linux、moon 0.1.20261207）:
  `cases=281 fixtures=74 passed=281 failed=0 cells=2642/2642`、`self_check=1226/1226`、
  `ssa_e2e simplify: cases=35`。

### 7.2.2 Phase 10 メモリ・ループ最適化（S10、ON/OFF/engine 3 者比較）

`tools/ssa_e2e/simplify_cases.mbt` の `S-*` に追加した Phase 10 の 16 ケース
（fixture `S10`）。メモリ系は 1 page（または 0 page）+ active data segment を使い、
各ケースは規則を明示した ON・規則なし OFF・engine オラクルの 3 者を比較する。

| ID | 適用パス | 内容 | 期待 applied | variants |
|---|---|---|---|---|
| S-ADDR-pos | `addr` | offset=0 の checked i32.load で `mem_addr` 省略（addr 0/4/8） | 1 | 3（in-bounds） |
| S-ADDR-oob | `addr` | 省略後も checked の OOB trap を保持（addr=0x7ffffff1） | 1 | 1（trap:out_of_bounds） |
| S-ADDR-const-off | `addr` | const 0 + offset 4 を `v + 4` へ即値化 | 1 | 1 |
| S-ADDR-wrap | `addr` | 不明 addr + offset 4 は u32 wrap/trap を保存し即値化しない | 0 | 1（0xfffffffc で trap） |
| S-BCE-pos | `bce` | const 0 への 4B load は min 1 page で BCE 証明（checked 省略） | 1 | 1 |
| S-BCE-oob | `bce`,`addr` | const 65534 + 4B は BCE せず OOB trap を保持（addr のみ 1） | addr=1,bce=0 | 1（trap:out_of_bounds） |
| S-BCE-zero | `bce` | 0 page メモリは下限 0 で BCE しない | 0 | 1（trap） |
| S-LOAD-FWD-pos | `load-fwd` | store i32 42 → 同アドレス load i32 を値へ転送 | 1 | 3（0/4/65532） |
| S-LOAD-FWD-trap | `load-fwd` | load 転送後も store の OOB trap を保持 | 1 | 1（65534 で trap） |
| S-LOAD-FWD-width | `load-fwd` | i32.store → i32.load8_u は幅/拡張違いで転送しない | 0 | 3（部分幅の値） |
| S-LOAD-FWD-alias | `load-fwd` | addr+2 への重なり store を跨いで転送しない | 0 | 2（0x77883344 / 0x0c0d0304） |
| S-STORE-ELIM-pos | `store-elim` | const 0 への同幅 2 連続 store の先行を除去 | 1 | 1（2） |
| S-STORE-ELIM-trap | `store-elim` | OOB になり得る 2 連続 store は除去しない | 0 | 1（trap） |
| S-STORE-ELIM-read | `store-elim` | 間に load がある store は観測され得るので除去しない | 0 | 1（42） |
| S-LICM-pos | `licm` | loop 内の不変 `n+n` を while 外へ hoist（n=0 の zero-trip 含む） | 1 | 4（n=0/1/2/5 → 0/2/8/50 = 2n^2） |
| S-LICM-trap | `licm` | trap し得る `x / d` は guard を越えて hoist しない | 0 | 2（cond=1,d=0 で trap しない） |

- Phase 10 の実測値は Phase 10 worktree の `tools/ssa_e2e` 実行結果を
  `tools/ssa_e2e/README.md` §実測に記録する（本節は fixture 定義）。

### 7.2.3 Phase 11 式復元（S11、ON/OFF/engine 3 者比較）

`tools/ssa_e2e/simplify_cases.mbt` の `S-*` に追加した Phase 11 の 9 ケース
（fixture `S11`）。`expr` は lower 時の式復元計画で、各ケースは `expr` を明示した ON・
規則なし OFF・engine オラクルの 3 者を比較する。結果の一致に加えて、副作用の重複・消失、
早過ぎる評価、trap 順序、240 文字超の式、多値 call、SIMD、メモリ、atomic の扱いを固定する。

| ID | 適用パス | 内容 | 期待 applied | variants |
|---|---|---|---|---|
| S-EXPR-pos | `expr` | `x*5+7` の単一使用の純粋連鎖（const 2 + mul + add）を展開 | 4 | 3（x=0/5/-1） |
| S-EXPR-mem | `expr` | `store(addr, val+1)` → `load(addr)`。値の純粋式だけ展開し store→load 順序を保存 | 2 | 3 |
| S-EXPR-i64-store8 | `expr` | `i64.add` の結果を `i64.store8` の値へ展開。`(p_1 + p_2).to_int()` の括弧付き描画をビルドで固定 | 2 | 2（addr 0/1） |
| S-EXPR-load-multi | `expr` | load 結果を `local.tee` で保存し store 後に 2 回使用。load の複製・移動で store 後の値が混ざらない | 2 | 2（addr 0/4） |
| S-EXPR-trap-order | `expr` | if の前の OOB load を then 枝へ遅らせない（cond=0 でも trap） | 0 | 1（trap:out_of_bounds） |
| S-EXPR-multi-call | `expr` | 多値結果 (x,x) の call を展開せず、結果を add で消費 | 1 | 2（x=5/-1） |
| S-EXPR-call-once | `expr` | global を +1 する call を 1 回だけ実行し結果を 2 回使用（call を複製しない） | 3 | 1（結果 2） |
| S-EXPR-simd | `expr` | v128.const 3 + v128.xor 2 + extract_lane。描画式が 240 文字を超えてもコスト内なら展開 | 6 | 1（0x55555555） |
| S-EXPR-atomic | `expr` | shared memory の i32.atomic.load は単一使用でも展開しない | 0 | 2（addr 0/4） |

- Phase 11 の実測値は `tools/ssa_e2e/README.md` の実測節に記録する（本節は fixture 定義）。

### 7.3 e2e 方式の決定（design §15-7）

| 案 | 内容 | 判定 |
|---|---|---|
| 案2: 新規 `tools/ssa_e2e`（局所オラクル実装） | 最小ツール。E の手書き Wasm を strict 固定で生成→native ビルド→実行→Node エンジンオラクルと比較 | **採用（Phase 1）** |
| 案3: 案2 + オラクル核を `tools/diff_oracle` へ共有化 | roundtrip の Node 呼び出し・trap 分類を共有ライブラリ化 | Phase 2 以降の独立 PR（roundtrip smoke 4140/4140 再実測を合格条件に含める） |

決定理由: strict は「全関数が新経路で生成されたことを統計で断言する」ため、roundtrip のセル単位フォールバック意味論と同居しにくい。
Phase 1 では `tools/roundtrip` を変更しない（既存 4140 セル基準を動かさない）。`tools/ssa_e2e` 内で Node オラクルの JSON 契約
（status/view/trap 分類、`OK:i32:0x...` / `OK:i64:0x...` / `OK:void`）を実装し、契約テストで固定する。

補足:
- Phase 1 は E01〜E10 で native release ビルドをケースごとに行う（1〜3 秒/件）。遅ければ Phase 2 で非 trap ケースを統合する。
- オラクルは `engine` を必須、`wasm5` は Phase 2 以降。
- 生成パッケージのビルドは既存 roundtrip と同じ `moon build --target native --release runner` を再利用する。

## 8. Phase ゲーティング（design §12 / §15 との対応、v3）

| Phase | 件数 | ID |
|---|---|---|
| Phase 1 に置く | 68 | A01-A10 / B01,B02,B04-B12 / C01-C24 / P01-P05 / D01-D08 / E01-E10 |
| Phase 2a に置く | 19 | A13-A18 / B13-B15 / E11-E20 |
| Phase 3 に置く | 23 | A19-A26 / B03 / B16-B18 / E21-E31 |
| Phase 4 に置く | 28 | A11,A12,A27-A40 / B19-B21 / E32-E40 |
| Phase 5 に置く | 27 | S-R01-* / S-R02-* / S-R03-* / S-R04-* / S-R05-* / S-ALL（ON/OFF/engine 3 者比較） |
| Phase 9 に置く | 8 | S-CONSTPROP-pos/trap / S-CSE-pos/neg / S-DCE-pos/trap / S-RANGE-pos/neg（独立パスの ON/OFF/engine 3 者比較、fixture S09） |
| Phase 10 に置く | 16 | S-ADDR-pos/oob/const-off/wrap / S-BCE-pos/oob/zero / S-LOAD-FWD-pos/trap/width/alias / S-STORE-ELIM-pos/trap/read / S-LICM-pos/trap（メモリ・ループ最適化の ON/OFF/engine 3 者比較、fixture S10） |
| Phase 11 に置く | 9 | S-EXPR-pos/mem/i64-store8/load-multi/trap-order/multi-call/call-once/simd/atomic（式復元の ON/OFF/engine 3 者比較、fixture S11） |
| Phase 2 以降へ送る | 3 | A11,A12（i64.const は Phase 4）、B03（Builder の block/br 構築は Phase 3） |

- 合計: 68 + 19 + 23 + 28 + 27 + 1 + 2 + 6 + 6 + 3 + 4 + 3 + 4 + 4 + 4 + 4 + 4 + 4 + 4 + 4 + 4 + 1 + 4 + 4 + 4 + 2 + 8 + 16 + 9 = **274**（A93 / B21 / C24 / P5 / D8 / E63 / S60）。
- Phase 2a の追加: mutable local（A13/A14/B09）、select（A15）、drop（A16）、除算（A17/A18）、
  適格性（B13）、構造命令のゲーティング（B14/B15）、e2e（E11-E16）。
- Phase 2a/3 の Verifier 負例は `internal/ssa/verify_wbtest.mbt` の C19-C57 + `verify_structured_wbtest.mbt` の C43-C57（構造系）に置く。

## 9. 未決事項（Phase 0 レビュー後にすべて決定）

以下のとおり design §15 で決定した（v1 の質問は履歴として残さない）。

1. 構造型（Block/Loop/If/BrIf/BrTable）と Verifier の構造検査は **Phase 1 に含める**（design §15-1）。
   B03 の深さ検査は Verifier/Builder の Phase 2 実装（Builder の block 構築と同時）。
2. 可変 local は **Phase 1 はフォールバック**（理由 `mutable-local`）。状態スレッディングと lower は Phase 2（§15-2）。
3. strict/TranspileError の CLI は **非ゼロ終了**（§15-3）。実装は `@env.exit(1)`。
4. `ssa_eligibility_reason` は到達不能コード（無条件終端後）を走査しない。`unreachable` は Phase 1 ホワイトリスト（§15-4）。
5. フォールバック理由キーは `"<mnemonic>@<instr_index>"` と `multi-memory` / `memory64` /
   `memory-absent` / `global-immutable-set:<gidx>` / `table-type:<name>` /
   `call_indirect@<idx>` / `call_indirect-table-type:<name>` 等。Phase 7-call/ref/table/bulk/multi で
   解消した `global-import` / `call-import` / `call-param-type:<name>` / `call-result-type:<name>` /
   `call_indirect-table-import` / `call_indirect-param-type:<name>` / `call_indirect-result-type:<name>` /
   `multi-value-result` は現在の理由キーではない。
   mnemonic は全 265 命令の表（root `instr_mnemonic.mbt`）に従う（§15-5、§15-16）。
6. dump v1 を design §7.4 の形式で凍結（§15-6、§15-18）。SSI 生成関数のみ・関数索引昇順。
7. e2e は `tools/ssa_e2e` 局所実装。roundtrip は変更しない（§15-7）。
8. `OK:void` は `ssa_e2e` 内で扱う（§15-8）。roundtrip runner は変更しない。
9. `--dump-ssa` は SSI 生成関数のみ（§15-9）。
10. 状態は関数終了で破棄し、body の results は `Func.results` のみ。fallthrough は `Yield(Func.results)`（§15-10、§15-13）。

### 9.1 Phase 1 e2e の実行モード（strict / fallback）

`tools/ssa_e2e` は次を区別する（E の区分はこれに従う）:

- **strict モード**: `transpile_with_ssa(..., { mode: SsaOn, strict: true })`。全生成関数が SSA 経由であることを
  `stats.ssa_functions` で断言し、`ssa_fallback_functions == 0` を検査する。E01/E02/E03/E06/E07/E08/E09/E10-strict。
- **fallback モード**: `{ mode: SsaOn, strict: false }` で不適格関数が理由付きで Legacy にフォールバックし、
  生成パッケージが正しく実行できることを検査する。E04/E05（i64.const）と E10-fallback。

`--self-check` は検査器自身の有効性を確認するフラグ:
1. 期待値を 1 ビット改ざんしたケースを比較器に通し、不一致として検出できること
2. runner の出力を改ざんしたケースでオラクル不一致として検出できること
3. strict 期待エラーを成功扱いに変更したケースで失敗すること
を検査し、`self_check: N/N` を出力する（生成・ビルドは再実行しない）。

## 10. 既存資産の再利用箇所と非改変の約束

| 用途 | 既存資産（読取のみ） |
|---|---|
| Wasm バイト列のセクション配列構築 | `wasm2moon_test.mbt` の `make_wasm`（同形ヘルパを新規 wbtest 内に複製）。`tools/eval_order_regression/main.mbt` の `make_i32_module`、`tools/roundtrip/handwritten_suite.mbt` の `hw_make_i32_module`（global/memory/import の拡張例） |
| 生成関数名・呼び出し規約 | `emitter_func.mbt` の `f_<wasm_idx>` 命名、`emitter_pkg.mbt` の `pub fn` 生成、`tools/common/codegen.mbt` の `parse_chunk_funcs`（`pub fn f_`） |
| 生成パッケージのビルド・実行 | `tools/roundtrip/main.mbt` の `run_transpiled_single`（gen ディレクトリへ transpile → runner 生成 → `moon build --target <t> --release runner` → node/ネイティブ実行） |
| Node engine オラクル | `tools/roundtrip/oracles.mbt` の `run_node_engine_single`（値形式 `i32:0x%08x` / `i64:0x%016x` / `void`、trap 分類） |
| trap 分類 | `tools/roundtrip/main.mbt` の `classify_mbt_runtime`（`wasm trap: unreachable` 等） |
| 公開 API | `decode : Bytes -> WasmModule raise DecodeError`、`transpile : WasmModule -> TranspileConfig -> TranspileOutput raise TranspileError`（`pkg.generated.mbti`） |
| 設定・統計 | `emitter_rt.mbt` の `TranspileConfig` / `TranspileStats`。`SsaMode`、`ssa_functions` 等 4 フィールドは加算のみ（design §1.7, §9） |

- **既存テストの期待値・skip・ratchet・テスト構成は改変しない。** 追加するのは新規ファイル（A/B: Root の `ssa_fixtures_wbtest.mbt`、C/D: `internal/ssa` の新規 `_wbtest.mbt`、E: `tools/ssa_e2e/`）のみ。
- `tools/diff_oracle` 抽出（§7.3 案3）を採用する場合も、roundtrip の**テスト期待値は変えない**。smoke の再実測は既存基準値（4140/4140）との比較で行う。

## 11. 実装マッピング（Phase 1 PR の想定）

| 新規/変更 | ファイル | 本目録の担当 |
|---|---|---|
| 新規 | `internal/ssa/`（型、Builder、Verifier、dump） | C/D のテストは `internal/ssa/*_wbtest.mbt` |
| 新規 | Root `ssa_build.mbt` | A/B |
| 新規 | Root `ssa_wbtest.mbt` | A/B/D（`make_wasm` ヘルパ含む） |
| 新規 | `tools/ssa_e2e/`（`moon run --target native`） | E |
| 加算 | `SsaMode`/`SsaOptions` と `transpile_with_ssa`（`TranspileConfig` は不変） | B06/B07/E10 |
| 加算 | `TranspileStats` に `ssa_functions` 等 4 フィールド | A/B/E の統計 assert |
| 加算 | `cmd/main` に `--ssa`, `--ssa-strict`, `--dump-ssa` | B07 CLI 変種、D07 |
| 変更 | `tools/roundtrip`（オラクル核を `tools/diff_oracle` へ移す場合のみ） | 意味論不変。smoke 4140 再実測が合格条件 |

## 12. 実行予定コマンド（Phase 1）

```bash
cd <wasm2moon リポジトリ>
export PATH="$HOME/.moon/bin:$PATH"

# unit / golden / 負例（A-D）
moon test --target all
moon check --deny-warn

# e2e（E）
moon run --target native tools/ssa_e2e -- --oracle engine

# dump golden（D07、CLI 形は Phase 1 で確定）
moon run cmd/main -- --ssa=on --dump-ssa /tmp/ssa/main.ssa /tmp/ssa/in.wasm /tmp/ssa/gen

# 既存回帰（Phase 0 実測基準の維持確認。数値は Phase 0 基準値（[baseline.md](baseline.md)））
moon test --target all --release
moon run tools/eval_order_regression --target native
# roundtrip smoke 4140/4140（tools/diff_oracle 抽出を採用した場合の必須確認）
```

## 13. 参考: Phase 0 の実測基準（差分担当が固定済み）

- release 単体: native 54/54, js 36/36, wasm 36/36, wasm-gc 36/36（exit 0）
- eval_order_regression: 144/144
- roundtrip smoke（engine+wasm5, off/prior/recover, js/native/wasm）: 4140/4140
- spec_runner ratchet: js/native 各 7449/7449、0 divergences、0 regressions
- 詳細: [baseline.md](baseline.md)

本目録の fixture は Phase 1 で追加しても上記既存基準を変えない（E 系は新規ツールの独立実行）。既存基準を変える必要が出た場合は、変更ではなく**加算**として Root の承認を仰ぐ。
