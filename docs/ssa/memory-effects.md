# Phase 7 メモリ効果モデル（SSA の読み書き・trap・順序）

- 基準: main `9c63123`（Phase 0-6 + SIMD S0-S2 マージ後）
- 対象: Phase 7（memory/global/table/call/多値）と SIMD S3（メモリ 22 命令）の共通前提。
- 承認済み方針: **S3 は Phase 7 全体を待たない**。ただし「実アクセス幅・副作用順序・トラップ条件」と
  「基本 load/store（i32/i64/f32/f64）+ `v128.load`/`v128.store`」の検証後に着手する。

## 1. 決定

1. **IR**: `Load(LoadKind, MemArg, addr, out)` / `Store(StoreKind, MemArg, addr, val)` を基本とし、
   lane 系は `LoadLane(kind, memarg, lane, addr, vec, out)` / `StoreLane(kind, memarg, lane, addr, vec)`
   （S3b で 4/4 命令。lane 数 16/8/4/2、addr と vec の 2 入力）。`MemArg { align : Int32; offset : Int32 }` は `internal/ssa` に定義し、
   root の `ast.MemArg` から変換する。**memory 0 のみ**（multi-memory/memory64 は対象外）。
2. **効果**: すべてのメモリ op は `may_trap = true` かつ read/write のいずれか。`Call` は全リソースの
   読み書き + `calls` + `host_reentry` + `may_trap` の保守的バリア（ホスト import は `Runtime` を受けて
   再入し得るため）。順序保証は既存の「movable でない op の DFS pos 狭義単調」をそのまま使う。
3. **状態**: Phase 7 初期は ambient（`rt.mem` / `rt.g_N` / `rt.tables`）。メモリを値・effect token として
   IR に threading しない。`Func.local_inits` / `mutable_locals` / Region の状態は local 専用のまま。
   メモリ版数・エイリアス解析は Phase 9/10 の解析側に置く。
4. **境界検査/トラップ**: Legacy と同じ語彙 `wasm trap: out of bounds memory access`、同じ順
   （operand 評価 → 実効アドレス → 幅込み境界検査 → アクセス）。非アトミックな非アラインは許容（trap しない）。
   `mem_addr` の `0x7FFFFFF0` 上限と MoonBit `Int`（32-bit）により **4GiB 超は未対応**（O1 は本 PR で確定。Int64 化は別 PR）。
5. **S3（完了）**: 22 命令（v128.load/store、拡張 load 6、splat 4、zero 2、lane load/store 8）を本モデルで実装。
   runtime は `Memory::check_v128` / `Memory::check_bytes(addr, width)` で境界検査し、`@simd.v128_load*` /
   `@simd.v128_store*`（`FixedArray[Byte]` + offset）を呼ぶ。`rt` は `@simd` 非依存、chunk のみ import する。
6. **段階**: Phase7-memory-1（基本 load/store + 効果/Verifier/dump + e2e）→ call バリア →
   S3-SIMD-memory → global/table/call/多値 → bulk memory → Phase 8 atomics → Phase 9/10 最適化。

## 2. 既存の意味論（Legacy から引き継ぐ）

- `Memory { mut data : FixedArray[Byte]; mut pages; mut byte_len; max_pages }`、`grow` は失敗で `-1`（trap しない）。
- `mem_addr(base, offset)` は u32+u32 を u64 で計算し `> 0x7FFFFFF0` で OOB abort。
- checked load/store は `limit = byte_len - width` と u32 比較で OOB abort。`*_unchecked` は Phase 9/10 の BCE 用で
  Phase 7 初期は使わない。little-endian、sub-width store は truncate。
- 非アトミックは align 即値を実行時検査しない。atomic のみ unaligned trap（Phase 8）。
- global: `rt.g_N`、`snapshot_read(Global)`/`rt.g_N = v`。table/call: `rt.tables`、`fn_sig_<sid>`、`func_packed`、
  未初期化/型不一致 trap。いずれも Phase 7 の各 PR で効果フラグと順序を確定する。

## 3. S3 の前提と合格条件

- S3 着手前に検証する最小セット: i32/i64/f32/f64 の load/store 8 命令、sub-width（load8_s/u、load16_s/u、load32_s/u、
  store8/16/32）、`v128.load` と `v128.store`。各幅で境界（最終有効位置/1B 超過）、非アライン、巨大 offset、
  部分 store 失敗時のメモリ不変、他関数・再入との順序。
- S3 の 22 命令は同じ checked wrapper と効果モデルを使う。lane 命令の lane 即値範囲は decode/Verifier で検査。
- 未実装・未検証を合格にしない。O1 は「4GiB 超は未対応（`0x7FFFFFF0` 超で OOB trap）」で確定済み。

## 4. PR 分割案

1. Phase7-memory-1: 基本 load/store の IR・効果・Verifier・dump・root 配線・e2e（O1 確定済み）
2. Phase7-call-barrier: call/call_indirect の効果と順序、ホスト再入のテスト
3. S3-SIMD-memory: v128 load/store、extend/splat/zero/lane 22 命令
4. Phase7-global/table/多値、5. bulk memory、6. Phase 8 atomics、7. Phase 9/10 最適化

## 5. 未決事項

- O1（Phase 7-memory-1 の確定）: MoonBit `Int` 32-bit と `mem_addr` の `0x7FFFFFF0` 上限により **4GiB 超は未対応**。
  OOB は `wasm trap: out of bounds memory access`。Int64 化は別 PR。
- O2: `Call` バリアの粒度（全リソースか、import/export で分けるか）。Phase 9/10 の CSE/DCE との相互作用。
- O3（解決済み）: `Load`/`Store` の dump は schema v1 の行追加で確定。形式は
  `v6 = i32.load offset=4 align=2 addr=v0 : i32` / `store i32.store8 value=v2 addr=v0 offset=0 align=0`
  （offset/align は u32 10 進、pos 非表示）。
- O4: アトミックの順序モデル（Phase 8 で別途）。


## 6. Global の効果（Phase 7-global）

- `global.get` は `reads_global=true`、`global.set` は `writes_global=true`。どちらも `orders_ops=true`、`may_trap=false`。
- 対象は定義 global（i32/i64/f32/f64/v128）。imported global は root で `global-import` 不適格、参照型は不適格。
- immutable global への set は SSA 経路で明示エラー（invalid wasm）。
- ambient は `rt.g_N`（`Runtime` の可変フィールド）。順序は既存の pos 単調順序で固定し、DCE は未使用 get のみ削除可、
  set は削除しない。R01-R05 は get/set を書き換えない。


## 7. Call の効果（Phase 7-call）

- `call` は `calls=true`・`may_trap=true` に加え、任意の callee がメモリ・global・table を読み書きし
  ホストへ再入しうるため、`reads_memory`/`writes_memory`/`reads_global`/`writes_global`/`reads_table`/
  `writes_table`/`host_reentry`/`nan` をすべて true とする保守的モデル。`orders_ops=true`。
- DCE は呼び出しを削除しない（結果未使用でも `let _ =` または式文で残す）。R01-R05 は Call を書き換えない。
- 直接 call / call_indirect は Phase 7 で imported 関数・参照型シグネチャ・imported funcref table・
  多値結果にも対応した（§8 は Phase 7-indirect 時点の効果モデル）。多値結果は
  `let (v_a, v_b) = ...` / `let (_, v_b) = ...` / `let _ = ...` で束縛するが、効果モデルは
  従来どおり calls/may_trap/memory/global/table 等を保守的に立てる。


## 8. call_indirect の効果（Phase 7-indirect）

- CallIndirect は Call と同じ保守的効果（`calls`・`may_trap`・memory/global/table read/write・`host_reentry`・`nan`、
  `orders_ops=true`）で、table 参照自体も含む。DCE 不可、R01-R05 非書換え。
- index と args は無条件に実体化し、Wasm の評価順（args → index）を保持する。
- trap は OOB table index → 未初期化要素 → シグネチャ不一致の順で、既存 runtime の abort 文言と一致させる。

## 9. bulk memory と memory.size/grow の効果（Phase 7-bulk）

- `memory.size` は `reads_memory=true`（順序固定、trap なし、未使用なら DCE 可）。
  `memory.grow` は `writes_memory=true`（trap しない。失敗は -1）。どちらも memory 0 固定。
  runtime の実効上限は MoonBit `Int`（32-bit）の都合で 32767 pages（約 2GiB 弱）で、
  それを超える grow は `-1` を返す（O1 の実効上限。4GiB 超未対応は従来どおり）。
- `memory.init` は `may_trap` + `reads_memory` + `writes_memory`、`memory.copy` は
  `may_trap` + 読み書き、`memory.fill` は `may_trap` + 書き込み。`data.drop` は
  data/elem セグメント状態を変えるため、既存 Effect の語彙では保守的に
  `writes_memory=true` として順序固定する（将来のデータ/セグメント別エフェクトは Phase 9/10）。
- 境界・trap 語彙は既存 runtime の `Memory::write_slice` / `Memory::copy` /
  `Memory::fill` と同一（`wasm trap: out of bounds memory access`）。trap 検査は
  書き込み前に行い、部分書き込みを残さない。重なり copy は `blit_to` の memmove 意味論。
- `memory.grow` は `Runtime.mem.data` を差し替えるため、v128 メモリ式を持つ関数では
  grow 直後に `_w2m_mem_data` を再読込する（Call/CallIndirect と同じトリガ）。

## 10. 参照型と table の効果（Phase 7-ref/table）

- `ref.null`（Const の `NullRef`）・`ref.is_null`・`ref.func` は pure。
- `table.get` / `table.set` は `may_trap` + table 読み書き。SSA lower は call_indirect と同じ
  符号なし明示 bounds check を先に置き、OOB を `wasm trap: out of bounds table access` に揃える。
- `table.size` は `reads_table`（順序固定、trap なし、未使用なら DCE 可）。
  `table.grow` は table 読み書き（trap せず失敗 -1、DCE 不可）。`table.fill` / `table.copy` /
  `table.init` は `may_trap` + table 書き込み（copy/init は読み取りも）。`elem.drop` は
  セグメント状態を変えるため保守的に `writes_table` として順序固定する。
- 参照値は Legacy と同じ `Int`（null=-1、funcref は関数索引）。table 要素型は
  funcref/externref のみを SSA 適格とし、非参照 table は `table-type:<name>` で不適格。
- imported 関数・imported global・imported table は runtime の既存スロット
  （`rt.fn_sig_*` / `rt.g_N` / `rt.tables`）をそのまま使う。ホストからの値注入は未実装。


## 11. Phase 9 最適化パス（constprop / cse / dce / range）の効果契約

- 基準: worktree `feat/p9-opt`（base `838a8a6` = feat/p7-multi、Phase 8 atomic 統合前）。
  Phase 8 の atomic op は本節の分類表に未反映であり、統合時に
  `op_effect` / `op_is_removable` / `op_output` / `op_inputs` / `cse_decision` へ追加して
  「trap・副作用を落とさない・CSE/constprop の対象にしない・range は ⊤」を固定すること。
- **DCE**（`internal/ssa_pass/dce.mbt`）: 削除するのは `op_is_removable` が true の演算
  （`Const`・非 trap 整数 `Bin`/`Un`・`Cmp`・`Select`・`GlobalGet`・`MemorySize`・
  `TableSize`・`RefIsNull`・`RefFunc`・pure SIMD）で、結果が未使用かつ trap しないもの。
  残す（`dce:kept-trap` / `dce:kept-effect` / `dce:kept-call` / `dce:kept-state` /
  `dce:kept-control`）: div/rem・trunc・load/load_lane/table.get、store/store_lane・
  global.set・memory.grow・bulk・table 書き込み・elem/data.drop、call/call_indirect、
  local.set/local.tee、block/loop/if/br_if。`Drop` は `op_effect` が pure で評価は入力の
  定義 op が担うため除去し、その入力が movable なら連鎖削除する（trap/効果の入力 op は残る）。
  `local_inits` の合成 init Const（pos < 0）と状態写像は削除しない。DCE の前後で
  `@ssa.verify` を実行し、違反は `SimplifyError`（不正 IR を DCE で隠さない）。
- **CSE**（`cse.mbt`）: 同一 Region 内の純粋・非 trap 整数演算だけを統合する。trap
  （`cse:trap-op`）、浮動小数点（`nan` 効果、`cse:float-nan`）、メモリ/global/table/call/
  bulk/atomic（`cse:effectful-op`）、状態（`cse:state-op`）、SIMD/参照型
  （`cse:unsupported-op`）は対象外。読み取り再実行をまとめないため、`global.get`・
  `memory.size`・`table.size`・load はたとえ同じ入力でも CSE しない。領域を跨ぐ移動・
  可換性の正規化はしない。
- **定数伝播**（`constprop.mbt`）: 整数 `Bin`/`Un`/`Cmp`/`Select` のみ。浮動小数点・
  trunc/reinterpret・v128/参照型・メモリ/global/table/call には触れない。div/rem は
  trap しないと値レベルで確認できる場合だけ折り畳み、`b == 0` や `div_s(MIN,-1)` は
  元の op と trap を残す（`constprop:trap-preserved`）。副作用 op の結果・順序は変えない。
- **範囲解析**（`range.mbt`）: メモリ・global・table・呼び出しの効果はモデル化しない。
  load/global.get/call/table.get 等の整数結果は ⊤（`range:unsupported-op`）、
  trap し得る div/rem/trunc の結果も ⊤ で、trap を削除する判断はしない。解析は IR を
  変更せず、Phase 10 の BCE/アドレス簡約が事実を使う際に trap 保存の証明と反例テストを
  別途要求する。
