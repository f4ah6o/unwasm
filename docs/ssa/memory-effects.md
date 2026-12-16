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
- O4（Phase 8 で確定）: アトミックは `sync=true`・`orders_ops=true`・DCE 不可、順序は
  既存の pos 狭義単調順序で固定する（§11）。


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

## 11. atomic の効果と契約（Phase 8）

- 対象: threads proposal の atomic 67 命令（0xFE）。SIMD 236 命令とは別集計。
  内訳: atomic load 7・atomic store 7・atomic RMW/xchg 42（6 演算 × 7 形状）・
  atomic cmpxchg 7・`memory.atomic.wait32/64` 2・`memory.atomic.notify` 1・
  `atomic.fence` 1。
- IR（`internal/ssa`）:
  - `AtomicShape` 7 種（`AtomicI32` / `AtomicI64` / `AtomicI32_8U` / `AtomicI32_16U` /
    `AtomicI64_8U` / `AtomicI64_16U` / `AtomicI64_32U`）が幅（1/2/4/8）・結果型（i32/i64）・
    自然アラインメント指数（0/1/2/3）・mnemonic・Runtime メソッド名を決める。
  - `AtomicRmwOp` 6 種（add/sub/and/or/xor/xchg）、`AtomicWaitKind` 2 種（wait32/wait64）。
  - `OpKind`: `AtomicLoad(shape, memarg, addr, out)` /
    `AtomicStore(shape, memarg, addr, val)` /
    `AtomicRmw(op, shape, memarg, addr, val, out)` /
    `AtomicCmpxchg(shape, memarg, addr, expected, replacement, out)` /
    `AtomicWait(kind, memarg, addr, expected, timeout, out)` /
    `AtomicNotify(memarg, addr, count, out)` / `AtomicFence`。
- 効果:

  | 命令 | may_trap | reads_memory | writes_memory | host_reentry | sync | orders_ops | DCE |
  |---|---|---|---|---|---|---|---|
  | atomic load | true | true | false | false | true | true | 不可 |
  | atomic store | true | false | true | false | true | true | 不可 |
  | atomic rmw / xchg | true | true | true | false | true | true | 不可 |
  | atomic cmpxchg | true | true | true | false | true | true | 不可 |
  | wait32 / wait64 | true | true | false | true | true | true | 不可 |
  | notify | true | true | false | true | true | true | 不可 |
  | fence | false | false | false | false | true | true | 不可 |

  - atomic は順序固定（`sync=true` で `orders_ops=true`）。未使用結果でも trap・副作用・
    順序を保持するため、簡約パスの DCE は削除しない。R01-R05 は atomic を書き換えない。
  - fence はメモリ操作・trap を持たず `sync` のみ。memory セクション無しのモジュールでも
    適格。
- 型と memarg:
  - address は i32。値型・結果型は shape の結果型（sub-width でも元の i32/i64）。
  - wait の引数は `[addr(i32), expected(wait32=i32 / wait64=i64), timeout(i64)] -> i32`、
    notify は `[addr(i32), count(i32)] -> i32`。
  - atomic の memarg align は threads 仕様どおり **自然アラインメントへの一致** を要求する
    （`2^align = access width`。過大・過小とも不正 Wasm）。非 atomic の `align <= natural`
    とは扱いが異なる。Builder・Verifier・Lower・Root 検証層で検査し、Root 検証層は
    `invalid wasm: atomic alignment must equal natural alignment: ...` を strict / 非 strict
    共通の明示エラーにする。
- メモリゲートと shared flag:
  - atomic は memory 0（32-bit）のみ。`multi-memory` / `memory64` / `memory-absent` は
    既存の理由キーで不適格。`atomic.fence` は memory ゲート対象外。
  - threads 仕様の検証規則は atomic に shared を要求しない（atomic は shared / unshared
    両方で valid。V8 も unshared atomic を受理する）。ただし wait は unshared で実行時
    trap する仕様である。既存 Legacy runtime は単一スレッド近似で shared を検査せず
    wait が 1/2 を返すため（Q3/Q17）、SSA も同じ Runtime メソッドを呼んで Legacy と
    挙動を一致させる。この差は既知制約として残す。
- trap と意味論（既存 Legacy runtime と一致）:
  - 実効アドレスは既存 load/store と同じく `@rt.mem_addr(addr, offset)`。
  - natural alignment 違反は `wasm trap: unaligned atomic`（`check_atomic_align`）。
    OOB は `wasm trap: out of bounds memory access`。順序は「実効アドレス計算 →
    整列検査 → 幅込み境界検査 → アクセス」。
  - wait32/64 は整列検査後に値を load して expected と比較し、不一致 1 / 一致 2 を返す
    （単一スレッド近似でブロックしない）。notify は整列検査と i32 load の後 0 を返す。
    fence は no-op。RMW/cmpxchg は load・op・store の単一スレッド実装（既存 runtime）。
  - i64 sub-width store は `.to_int()`、i64 の 8/16 ビット RMW/cmpxchg は入力を
    `.to_int()`・結果を `.to_int64()` する。i64.rmw32/cmpxchg_u は Int64 入出力のため
    変換しない（Legacy `emitter_func.mbt` と 1:1）。
- 簡約パス: `op_output`（load/rmw/cmpxchg/wait/notify は単一出力、store/fence は出力なし）、
  `op_inputs`（addr / val / expected / replacement / timeout / count）、
  `op_is_removable=false`、`rebuild_kind` は入力値の置換のみ。
- lower: 既存の `rt.mem.atomic_*` を呼ぶ 1 op = 1 文。未使用結果は `let _ =`、store と
  fence は式文で残す。スカラー atomic のみの関数は `_w2m_mem_data` 束縛を出さない。

## 12. Phase 9 最適化パス（constprop / cse / dce / range）の効果契約

- Phase 8 atomic 統合後: atomic op は §11 の効果・`op_output` / `op_inputs` /
  `op_is_removable=false` に従い、DCE では load/RMW/cmpxchg/wait/notify の未使用出力を
  `dce:kept-trap` として残し、store/fence は単一出力定義でないため rejected には列挙せず
  構造的に保持する。CSE では `cse:effectful-op`、constprop では `constprop:unsupported-op`、
  range では `range:unsupported-op` / ⊤ に分類される。trap・副作用を落とさず、
  CSE/constprop の対象にしないことをテストで固定する。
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

## 13. Phase 10 メモリ・ループ最適化の効果契約

- 対象規則は独立 ON/OFF の `addr`（アドレス簡約）/ `bce`（境界検査除去）/
  `load-fwd`（ロード転送）/ `store-elim`（冗長ストア除去）/ `licm`
  （ループ不変式移動）。`load-fwd` / `store-elim` は SSA IR を書き換え、
  `addr` / `bce` / `licm` は lower 時の計画・コード生成フラグ（`simplify`
  では計画・適用件数のみを記録し IR は不変）。OFF の dump・生成コード・
  `TranspileStats` の非ゼロ配列は Phase 9 と一致する（`applied` は 14 キー固定順で
  新規則 0 件、CLI サマリも 14 キー）。
- **メモリ下限の利用**: ランタイムのメモリは `Memory::new(min_pages, max_pages)`
  で初期化され、`memory.grow` はページ数を増やすだけで縮小しない（失敗時は -1）。
  したがってモジュールの初期 min ページ数（1..32767 pages、1 page = 65536B）は
  関数実行中の byte_len の下限であり、`call` / `grow` / 別名 store / atomic を
  跨いでも有効。`mem_min_pages <= 0` / `> 32767` または `has_memory=false` は
  「下限不明」として BCE を行わない（`bce:no-min-memory`）。
- **BCE の前提（`memopt.mbt`）**: アドレス SSA 値の範囲解析事実 `fact`（i32）に
  対し `fact.umax + offset_u32 + width <= min_pages * 65536` を証明できた
  load/store/load_lane/store_lane だけ、lower で checked wrapper /
  `check_v128` / `check_bytes` を外す（スカラーは `*_unchecked`、SIMD は
  `@simd.*` へ実効アドレスを直接渡す）。この条件は (1) u32 加算が溢れない、
  (2) 実効アドレス <= `0x7FFF0000` < `0x7FFFFFF0` で `@rt.mem_addr` が trap
  しない、(3) 幅込みで byte_len 内に収まる、ことを含む。OOB になり得る
  アクセス（事実 ⊤・offset 巨大・min 0・32767 超）は check を残す。
- **アドレス簡約の前提**: `offset=0` の checked アクセスは checked wrapper の
  境界検査（`addr_u32 > byte_len - width`、byte_len <= `0x7FFF0000`）が
  `@rt.mem_addr(addr, 0)` の `> 0x7FFFFFF0` trap を包含するため、`mem_addr` を
  省略して `addr` を直接渡す（trap 語彙は同じ `out of bounds memory access`）。
  offset>0 は `offset >= 0 && umax + offset <= 0x7FFFFFF0` を証明できたときだけ
  `addr + offset` に即値化する。負の Int32 オフセット（u32 で 2^31 以上）・
  不明 addr は省略しない（`addr:unproven`）。`atomic` は整列検査と OOB 検査の
  順序（unaligned atomic vs OOB）を保存するため対象外（`addr:atomic` /
  `bce:atomic`）で、Phase 8 の生成形（`@rt.mem_addr` + atomic runtime）のまま。
- **ロード転送**: 同一 Region 内で、同一アドレス（同一 SSA 値、または範囲解析で
  同じ i32 定数と分かる別 ValueId）・同一 offset・フル幅同一ビット表現の
  store→load、または同一アドレス/offset/`LoadKind` の load→load を既存値へ
  置換し load を削除する。間に `writes_memory`（store / grow / bulk / atomic
  書き込み）/ `calls` / `host_reentry` / `sync`（atomic / fence）/ `control` /
  trap / LoadLane / memory.size 等が入ると無効化する（`phase10_op_transparent`
  の純粋演算・local 状態・global get/set・非 trap 参照/SIMD のみ透過）。
  部分幅 store（store8/16/32）・幅/符号違い・別名 store・call/grow/atomic 越し
  は転送しない。store が成功して到達したなら同じ幅の load は trap せず、前の
  load が成功して到達したなら同じ load は trap しない（メモリ非縮小）ため、
  削除するのは冗長 trap のみで元の store / 前の load の trap は残る。
- **冗長ストア除去**: 同一 Region で透過演算だけを挟んだ同一アドレス・同一
  offset の上書き store（`width(B) >= width(A)`）のうち、A・B とも非 trap と
  証明できたものだけ A を削除する。非 trap 証明は (a) BCE 条件、または
  (b) 同 Region の先行 Load/LoadLane（同じアドレス・offset・幅 >= 対象幅）を
  ガードとするもの。上書き store B が trap し得る場合は trap 時に A の書き込み
  が観測されるため削除しない。間に load、trap、call/grow/bulk/atomic/table/
  制御、別名 store、StoreLane が入ると削除しない（`store-elim:trap-preserved` /
  `observed` / `barrier` / `not-overwritten` / `lane-unsupported`）。
  `atomic` / `StoreLane` / bulk の混在はすべて barrier/非対象として保存する。
- **LICM**: ループ直下の純粋・非 trap・NaN 自由度なしの演算（整数 Bin/Un/Cmp、
  Select、整数 SIMD、RefIsNull/RefFunc）で全入力が Loop op より前に定義済みの
  ものだけ lower が Loop 直前で 1 回実行する。trap（div/rem/trunc）、メモリ
  読み書き（load/store/grow/bulk）、call/call_indirect、atomic、global、状態、
  table、float/NaN は hoist しない（`licm:<reason>`）。IR・`Op.pos`・
  ValueId スコープ・Verifier は不変で、生成コードのみが変わる。ゼロ回・即
  脱出ループでも hoist 文は同じ制御位置なので Loop に到達しない実行では走らず、
  本体が即分岐する余分な実行も非 trap・副作用なしで観測不能。call/grow/atomic/
  別名 store で値が変わり得る load/global は不変とみなさない。
- **反例 fixture**: `tools/ssa_e2e` の S-ADDR-pos/oob/const-off/wrap、
  S-BCE-pos/oob/zero、S-LOAD-FWD-pos/trap/width/alias、
  S-STORE-ELIM-pos/trap/read、S-LICM-pos/trap と、各 whitebox テストで
  OOB trap・u32 wrap・符号/幅・別名 store・call/grow/atomic/fence barrier・
  部分 store・ゼロ回/即脱出ループ・trap 順序を固定する。

## 14. Phase 11 式復元（expr）の効果契約

- `expr` は lower 時の式復元計画（`internal/ssa_pass/expr_plan.mbt`）で、SSA IR・
  dump・Verifier を変更しない。規則 OFF の生成コード・統計は完全一致。
- 展開するのは「純粋・非 trap・副作用なし・状態/メモリ/global/table 読み取りなし・
  NaN 自由度なし」の単一出力 op のみ。**メモリ読み書きは一切展開しない**:
  `Load` / `LoadLane` / `Store` / `StoreLane` / `MemorySize` / `MemoryGrow` /
  `MemoryInit` / `DataDrop` / `MemoryCopy` / `MemoryFill` は `expr:memory`、
  atomic 全 67 命令（`AtomicFence` を含む）は `expr:atomic` で不適用。
  global は `expr:global`、table は `expr:table`、local 状態・`LocalTee` は
  `expr:state`、`call` / `call_indirect`（多値結果を含む）は `expr:call`、
  構造 op / `BrIf` は出力を持たないか候補外（件数に数えない）。
- したがって load/store の順序、trap 順序、memory.grow によるアドレス空間の変化、
  call の副作用・ホスト再入、atomic の sync 順序は式復元で変わらない。load の結果を
  複数箇所で使うコード（`local.tee` + `local.get` 等）でも、load を後続使用へ複製・
  移動しない（e2e S-EXPR-load-multi）。OOB load を分岐前に実行するコードでは、
  分岐が取られなくても trap が残る（e2e S-EXPR-trap-order）。
- メモリアクセスのオペランド（アドレス・store 値）に単一使用の純粋整数式がある場合、
  その式だけを使用箇所（load/store の addr / val 式）へ展開する。これは op 順・
  評価順（addr → val）を変えず、純粋非 trap なので trap/副作用の順序に影響しない
  （e2e S-EXPR-mem）。i64 sub-width store（`i64.store8/16/32`）では、展開した値を
  `.to_int()` のレシーバとして括弧付きで描画する（e2e S-EXPR-i64-store8）。
  addr / bce / licm の lower 計画とは独立で、相互作用は
  LICM の hoist 対象を `expr` が展開しないこと（`expr:licm-hoisted`）のみ。
- 未証明範囲: 純粋性分類と lower の対応、使用回数・Region・支配の健全性、評価順序
  保存一般（design §12.31）。これらは whitebox テストと e2e S11 で固定する。
