# tools/ssa_e2e — Structured SSA Phase 1/2a/3/4/5/6/7-memory-1/8 + SIMD S1/S2/S3a/S3b/S4a/S4b/S4c/S4d/S4e/S4f/S5a/S5b + Phase 9/10/11 独立パスの e2e 差分テスト

`docs/ssa/fixtures.md` §7 の E01-E40（Phase 1-4: 最小経路/状態/構造化制御/全算術）を
実行する（E25 は Phase 3 の追加ケース: 状態 join）。SIMD S1 は E41
（`v128.const` ×2 → `v128.xor` → `i32x4.extract_lane 3`）を `docs/simd/inventory.tsv`
に従って追加する（v128 は関数境界に出さない）。手書きの最小 Wasm を `decode` → strict SSA（または Phase 2 ゲーティングの
非 strict フォールバック）で transpile し、生成パッケージを実際に native release
ビルド・実行して、期待値と Node engine オラクルの両方に一致することを確認する。

Phase 6 はスカラー float の E44/E45 を追加する（f32/f64 の定数・二項・単項・比較、
変換 22、trunc の NaN/範囲外 trap）。f32/f64 の結果は runner が `f32:0xXXXXXXXX` /
`f64:0xXXXXXXXXXXXXXXXX` のビットで表示し、NaN は `nan:f32`/`nan:f64` 種別で比較する
（payload は非決定）。-0.0 はビット（f32 0x80000000）で区別する。

Phase 5 では、独立 SSA 簡約パス（R01-R05）の `S-*` ケースを追加する。各ケースは
**簡約 ON（規則を明示）・簡約 OFF（規則なし）・Node engine オラクル** の 3 者を
比較し、規則別の適用回数（`ssa_simplify_applied`）と不適用理由
（`ssa_simplify_rejected`）を assert する。結果は i64 のまま比較する。

Phase 9 では、独立 ON/OFF パス（`constprop` / `cse` / `dce` / `range`）の `S-*` ケース
8 個を fixture `S09` として追加する。各ケースは 1 パスだけを ON にして **ON・OFF・
engine オラクル** の 3 者比較を行い、`ssa_simplify_applied` の期待値（0 を含む）を
assert する。`constprop` は定数折り畳み（S-CONSTPROP-pos）と trap 保存
（S-CONSTPROP-trap）、`cse` は重複の統合（S-CSE-pos、2 件）と trap 演算の非統合
（S-CSE-neg）、`dce` は drop された純粋チエーンの削除（S-DCE-pos、6 件）と trap 保存
（S-DCE-trap）、`range` は解析のみで IR 不変（S-RANGE-pos、S-RANGE-neg）を固定する。
`range` ケースは生成パッケージ・実行結果が OFF と同一であることも差分セルで確認する。

Phase 10 では、メモリ・ループ最適化（`addr` / `bce` / `load-fwd` / `store-elim` /
`licm`）の `S-*` ケース 16 個を fixture `S10` として追加する。各ケースは ON・OFF・
engine オラクルの 3 者比較と `ssa_simplify_applied` の期待値（0 を含む）を行い、
`addr` は offset=0 の `mem_addr` 省略と 2GiB 上限/OOB trap/const offset 即値化/
u32 wrap 保存、`bce` は const アドレスの境界内成功（unchecked）と OOB・0 page
での非適用、`load-fwd` は store→load 転送・OOB trap 保存・部分幅/重なり store
非転送、`store-elim` は BCE 証明済み上書きの除去・trap し得る store と load に
観測される store の保持、`licm` はループ不変 `n+n` の hoist（n=0 の zero-trip 含む）
と guard を越える trap 演算の非 hoist を固定する。

Phase 11 では、式復元（`expr`）の `S-*` ケース 9 個を fixture `S11` として追加する。
各ケースは `expr` を明示した ON・OFF・engine オラクルの 3 者比較と
`ssa_simplify_applied` の期待値（0 を含む）を行い、単一使用の純粋連鎖の展開
（S-EXPR-pos）、store/load の値だけを展開して順序を守る場合（S-EXPR-mem）、
i64 sub-width store の値に展開した式を括弧付きで描画すること（S-EXPR-i64-store8）、
load 結果を store の後に 2 回使うコードで load を複製・移動しないこと
（S-EXPR-load-multi）、if の前の OOB load を枝へ遅らせない trap 順序
（S-EXPR-trap-order）、多値 call の非展開（S-EXPR-multi-call）、副作用のある
call を複製しないこと（S-EXPR-call-once）、240 文字を超える v128 式でも
コスト内なら展開すること（S-EXPR-simd）、atomic load の非展開（S-EXPR-atomic）を
固定する。既存の E47/E48/E49 等の trap 回帰は維持する。

Phase 7-memory-1 は基本 load/store 23 命令の E46/E46-store と、OOB trap・評価順の
E47 を追加する。E46 は memory 0 の 1 ページ + active data segment を使い、
offset/align/非アライン、little-endian、sub-width の符号拡張/truncate、f32/f64 の
ビット保持を i64 チェックサムで engine オラクルと比較する。E47 は最終有効位置/
1B 超過/幅超過/巨大 offset（`0x80000000`）/0 ページの OOB、部分 store 失敗時の
メモリ不変、同一アドレスへの複数 store、load と store の順序、addr→val の評価順、
未使用 load/store の trap 保持、if 両枝と loop 本体の store を
`trap:out_of_bounds` / `trap:divide_by_zero` と値で比較する。
部分 store 不変だけは runner の trap が `abort`（プロセス終了）で観測できないため、
Node の **trap 後メモリ読み**（同じ wasm を実行し、trap 後に `memory.buffer` を読む）と、
生成された `rt/memory.mbt` の checked store が「境界検査（abort）→書き込み
（`*_unchecked`）」の順であることの静的検査で確認する。

SIMD S3a は 16B 幅の `v128.load` / `v128.store` の E48 を追加する。1 ページ +
active data segment の memory に対し、16B の little-endian・lane 選択・offset・
非アライン（offset=7 / addr=3 / store addr=33）を i64 チェックサムで、
最終有効位置（65520 = byte_len - 16）成功・1B 超過（65521）・巨大 offset
（`0x80000000`）の OOB trap、未使用 load/store の trap 保持、store の addr→val
評価順、load/store の順序を engine オラクルと比較する。16B OOB store の
「1 バイトも書かない」は E47 と同じ Node の trap 後メモリ読みと、生成コードが
`rt.mem.check_v128`（`byte_len - 16` の境界式）を経由することの静的検査で確認する。

SIMD S3b は残り 20 命令（拡張 load 6・splat 4・zero 2・lane load 4・lane store 4）
の E49 を追加する。拡張 load（`v128.load8x8_s/u`・`v128.load16x4_s/u`・
`v128.load32x2_s/u`）はすべて **8B 読み**で、符号拡張・ゼロ拡張を lane 値で
区別し、非アラインと offset を含む。splat 4 は全 lane 複製、zero 2 は上位 lane
ゼロ、lane load/store 8 は指定 lane のみ更新（他 lane・前後バイト不変）を全 lane
抽出とメモリ読み戻しで確認し、lane 境界（lane 0 と最大値 15/7/3/1）を含む。
幅ごと（1/2/4/8B）の最終有効位置成功と 1B 超過 OOB、未使用 lane store / 拡張 load の
trap 保持、addr→vec の評価順、lane store→load の順序、OOB lane store の
「1 バイトも書かない」を engine オラクルと比較する。生成コードが
`rt.mem.check_bytes(@rt.mem_addr(addr, offset), width)` を正しい幅で経由すること、
rt の `check_bytes` が `byte_len - width` の検査だけを行うことは E48 と同じく
静的検査（と trap 後メモリ読み）で確認する。

SIMD S4a は v128 論理・bitselect・shuffle/swizzle の 7 命令
（`v128.not` / `v128.and` / `v128.andnot` / `v128.or` / `v128.bitselect` /
`i8x16.shuffle` / `i8x16.swizzle`）の E51 を追加する。data セクション不要で、
既知の 16 バイトパターンを `v128.const` で積み、結果を extract_lane で取り出して
i64 チェックサムへ畳む。チェックサムは lane ごとに異なる重み 131^(lane+1)
（mod 2^64）を掛けて加算するため順序依存で、lane の入れ替わりも検出できる。
`v128.not` / `and` / `andnot` / `or` は 8 ビット境界を含むパターン A/B、
`v128.bitselect` は A/B/C で `(a&c)|(b&~c)`、`i8x16.shuffle` は 2 入力 A/B から
lane 即値 0/15/16/31（A[0]/A[15]/B[0]/B[15]）を選択（全 16 lane 即値と境界即値
0/31 の交互列）、`i8x16.swizzle` は index 0..15（恒等）と範囲外 index 混在列
（API 実測の規約どおり index >= 16 は 0。16/17/31/32/127/128/254/255 を含む）を
検証する。生成コードが `@simd.v128_not` / `v128_and_` / `v128_andnot` /
`v128_or_` / `v128_bitselect(a, b, mask)` / `i8x16_shuffle(a, b, i0..i15)` /
`i8x16_swizzle(a, indices)` の形であることは静的検査で固定する。

SIMD S4b は i8x16 整数演算 17 命令
（`i8x16.abs` / `neg` / `popcnt`、`shl` / `shr_s` / `shr_u`、
`add` / `add_sat_s` / `add_sat_u` / `sub` / `sub_sat_s` / `sub_sat_u` /
`min_s` / `min_u` / `max_s` / `max_u` / `avgr_u`）の E52 系 6 ケースを追加する。
data セクション不要で、結果を E51 と同じ順序依存 i64 チェックサムへ畳む。
`E52-unary` は abs/neg の -128 wrap（`0x80`）と popcnt（0x00/0xFF/0x0F/0x01 など）、
`E52-addsub` は add/sub の wrap と add_sat_s/u・sub_sat_s/u の飽和境界
（127+1, 100+100, -128+-1, 255+1, 200+100, -128-1, 127-(-1), 0-1, 5-10）、
`E52-minmax-avgr` は signed/unsigned で大小が逆転する min/max と
`avgr_u` の `(a+b+1)>>1`（255+255, 1+2, 0+0 を含む）、
`E52-shift-shl` / `E52-shift-shr-s` / `E52-shift-shr-u` は count
0/1/7/8/9/15/255 を同じ 16B ベクタへ適用し、仕様の `count & 7` マスクと
shl の桁落ち・shr_s の符号拡張・shr_u のゼロ拡張を engine オラクルと比較する。
生成コードが実 API 名（`@simd.i8x16_abs` / `i8x16_add_sat_s` /
`i8x16_shl(v, s)` など）と正しい引数個数で、shift には呼び出し側の `& 7` を
付けない（mod 8 は MoonBit simd ライブラリ側の `shift & 7`）ことも静的検査で固定する。

SIMD S4c は整数比較 36 命令（i8x16/i16x8/i32x4 の `eq`/`ne`/`lt_s`/`lt_u`/
`gt_s`/`gt_u`/`le_s`/`le_u`/`ge_s`/`ge_u` の 10 ずつと、i64x2 の符号付き
`eq`/`ne`/`lt_s`/`gt_s`/`le_s`/`ge_s` の 6）の E53 系 4 ケースを追加する。
data セクション不要で、結果は V128 のマスク（真なら lane 全ビット 1、偽なら 0）。
`E53-i8x16` は 0x00/0x01、0x7F/0x80、0xFF/0x00 の s/u 差と等値 4 組、
`E53-i16x8` は 0x7FFF/0x8000、0xFFFF/0x0000 の s/u 差と等値 2 組、
`E53-i32x4` は 0x7FFFFFFF/0x80000000、0xFFFFFFFF/0x00000000 の s/u 差と
0x80000000 の等値、`E53-i64x2` は 0x7FFF.../0x8000... と -1/0、および等値
（0x8000.../0）の 2 入力対を全 6 演算へ適用し、抽出した全 lane を通し番号の
重み 131^(位置+1)（mod 2^64）の順序依存 i64 チェックサムへ畳む。マスクは
i8x16 が 0xFF/0x00、i16x8 が 0xFFFF/0x0000、i32x4 が 0xFFFFFFFF/0、
i64x2 が全 1/0 として `i8x16/i16x8.extract_lane_u`・`i32x4/i64x2.extract_lane`
に現れることを engine オラクルと比較する。生成コードが実 API 名
（`@simd.i8x16_eq(a, b)` 等）の 2 引数呼び出しで、各形状 1 回（i64x2 は
入力対 2 組で 2 回）現れ、比較結果を `.reinterpret_as_int()` 等で int 化しない
ことも静的検査で固定する。

SIMD S4d は i16x8 整数演算 18 命令（`abs` / `neg` / `q15mulr_sat_s`、
`shl` / `shr_s` / `shr_u`、`add` / `add_sat_s` / `add_sat_u` / `sub` /
`sub_sat_s` / `sub_sat_u` / `mul` / `min_s` / `min_u` / `max_s` / `max_u` /
`avgr_u`）の E54 系 8 ケースを追加する。abs/neg(-32768) の wrap、add/sub の
wrap と飽和境界、min/max の s/u 差、avgr_u、mul の i16 下位 wrap、
q15mulr_sat_s の丸めと +32767 飽和、shift count 0/1/8/15/16/17/255 の
`count & 15` マスクと符号/ゼロ拡張を順序依存 i64 チェックサムで engine
オラクルと比較する。

SIMD S4e は i32x4 整数演算 12 命令（`abs` / `neg`、`shl` / `shr_s` / `shr_u`、
`add` / `sub` / `mul`、`min_s` / `min_u` / `max_s` / `max_u`）と i64x2 整数
演算 8 命令（`abs` / `neg`、`shl` / `shr_s` / `shr_u`、`add` / `sub` /
`mul`）の E55 系 13 ケースを追加する。data セクション不要・trap なしで、
演算番号と lane の通し番号を重みに使う順序依存 i64 チェックサムで engine
オラクルと比較する。i32x4 は abs/neg(0x80000000) の wrap、add/sub/mul の
32-bit wrap（0x80000000*2、0xFFFFFFFF*0xFFFFFFFF）、min/max の s/u 境界
（0x7FFFFFFF/0x80000000、0xFFFFFFFF/0）、shift count 0/1/16/31/32/33/255 の
`count & 31` マスクと符号/ゼロ拡張、i64x2 は abs/neg(0x8000000000000000) の
wrap、add/sub/mul の 64-bit wrap（0x8000...*2、(-1)*(-1)）、shift count
0/1/32/63/64/65/255 の `count & 63` マスクと符号/ゼロ拡張を検証する。生成
コードの実 API 名（`@simd.i32x4_abs` / `i32x4_min_s` / `i32x4_shl(v, s)` /
`i64x2_mul` / `i64x2_shl(v, s)` など）・引数個数・shift に呼び出し側の
`& 31` / `& 63` を付けないことも静的検査で固定する。

SIMD S4f は narrow 4（i8x16/i16x8 の s/u 飽和）・extend 12（i16x8/i32x4/i64x2 の
low/high × s/u）・extmul 12（同じ 3 形状の low/high × s/u）・extadd_pairwise 4
（i8x16→i16x8 と i16x8→i32x4 の s/u）・dot 1（`i32x4.dot_i16x8_s`）の E56 系
11 ケースを追加する。data セクション不要・trap なしで、演算番号と lane の
通し番号を重みに使う順序依存 i64 チェックサムで engine オラクルと比較する。
narrow は飽和境界（i16→i8: 127/128/-128/-129、255、-1、65535 は i16 として -1
なので `_u` で 0、i32→i16: 32767/32768/-32768/-32769、65535/65536、INT_MIN）と
2 入力の連結順（第 1 引数が下位 lane、第 2 引数が上位 lane）、extend は負値の
符号拡張とゼロ拡張（0x80000000 が s で -2147483648、u で +2147483648）、
extmul は -128*-128=16384、255*255=65025、-32768*-32768、0xFFFFFFFF*0xFFFFFFFF
（i64x2 の u で 0xFFFFFFFE00000001）などの境界、extadd_pairwise は隣接ペア和
（負値、255+255、-32768+-32768）、dot は -32768*-32768*2 の 2^31 wrap と負値の
ペア積和を検証する。生成コードの実 API 名（`@simd.i8x16_narrow_i16x8_s` /
`i16x8_extend_low_i8x16_s` / `i64x2_extmul_high_i32x4_u` /
`i32x4_extadd_pairwise_i16x8_u` / `i32x4_dot_i16x8_s` など）・引数個数
（1 入力/2 入力）・呼び出し回数・結果を int 化しないことも静的検査で固定する。

SIMD S5a は f32x4 / f64x2 の浮動小数点 36 命令（splat 2・lane 4・丸め 8・
演算 22）の E57 系 8 ケースを追加する。data セクション不要・trap なしで、
`E57-splat-lane-f32x4` / `E57-splat-lane-f64x2` は splat（1.5・-0.0・最小
subnormal・±inf・NaN）、全 lane の extract_lane、extract→splat の往復、
全 lane の replace_lane（他 lane 不変）を検証する。`E57-arith-f32x4` /
`E57-arith-f64x2` は abs/neg の符号（-0→+0、+0→-0、-0→+0）、sqrt（0, -0, 4, 2,
-1, ±inf, subnormal）、add/sub/mul/div（通常値・±0・±inf・subnormal・NaN・
0 除算・overflow/underflow）を検証する。`E57-minmax-f32x4` /
`E57-minmax-f64x2` は min/max の NaN 伝播と pmin/pmax の引数順依存
（pmin(NaN,1) と pmin(1,NaN)、pmax も同様）および ±0 の規則差を固定する。
`E57-rounding-f32x4` / `E57-rounding-f64x2` は ceil/floor/trunc/nearest の
0.5 ties（nearest の ties-to-even）、負値、±0、整数境界（2^24/2^52）、±inf、
NaN を検証する。
NaN lane は payload が engine 間で異なるため生ビット一致を要求せず、抽出した
scalar の `f32.ne(x,x)` / `f64.ne(x,x)` で NaN 性を検査して NaN を既知の
canonical NaN（f32 0x7FC00000 / f64 0x7FF8000000000000）、非 NaN を生ビットへ
正規化してから重み付き i64 チェックサムへ畳み込む（SIMD の float 比較は S5c の
ため抽出後の scalar 比較を使う）。生成コードは実 API 名・引数個数・呼び出し
回数に加え、extract_lane の lane 即値分布、replace_lane の `(v, x, lane)`
引数順（第 3 引数が lane、第 2 引数が f32/f64 値）、f32/f64 ビット保持リテラルを
静的に検査する。

SIMD S5b は最後の 22 命令（f32x4 / f64x2 の比較 12・変換 10）の E58 系 8 ケースを
追加する。data セクション不要・trap なしで、`E58-cmp-f32x4` / `E58-cmp-f64x2` は
eq/ne/lt/gt/le/ge を NaN（eq/lt/gt/le/ge が偽・ne のみ真）・±0（eq/le/ge が真）・
大小・±inf・subnormal を含む入力対へ適用し、結果の V128 マスクを i32x4 lane として
`i64.extend_i32_u` で全 32 bit（0xFFFFFFFF/0）を比較する。`E58-demote-f64x2` /
`E58-promote-f32x4` は通常値・±0・±inf・subnormal・NaN（NaN 性で比較）と
demote の ties-to-even・overflow・上位 2 lane = 0、promote の正確拡張・下位 2 lane
選択（上位 2 lane 無視）を検証する。`E58-convert-f32x4` / `E58-convert-f64x2` は
INT_MIN/INT_MAX・-1・0・1・0x7FFFFFFF・2^24/2^31/2^32 境界の ties-to-even と、
f64x2 の下位 2 lane のみ変換（上位 2 lane 無視）を検証する。
`E58-trunc-sat-f32x4` / `E58-trunc-sat-f64x2` は NaN→0・±inf と範囲外有限値の
飽和・負値の `_u`→0・小数切り捨て・f64x2 の上位 2 lane = 0 を検証する。
trunc_sat の 2 ケースは、MoonBit native --release の `@simd.i32x4_trunc_sat_*`
定数伝播バグ（既知の toolchain 制約。`docs/simd/constraints.md` 参照）を避けるため、
i32 引数 0 を `i32x4.splat` + `v128.xor` で入力ベクタに混ぜた実行時入力を用いる
（値とテスト内容は定数入力と同一で、wasm2moon の lowering 意味論は不変）。生成コードは
実 API 名・引数個数・呼び出し回数に加え、比較/変換結果を V128 のまま int 化しないこと
を静的に検査する。

Phase 7-global は定義 global の `global.get` / `global.set`（i32/i64/f32/f64/v128、
不変・可変）の E59 系 6 ケースを追加する。scalar は `E59-scalar-const-get`（4 型の
const init と get）、`E59-scalar-set-order`（mutable global の set→get、set/get/set
順序、未使用 get の DCE）、`E59-scalar-bits`（f32/f64 の NaN payload・-0.0 のビット
保持 init/get/set）で、順序依存の i64 チェックサムを engine オラクルと比較する。
v128 は `E59-v128-get-simd`（`v128.const` 初期化 → get → i32x4.add/mul → 4 lane
チェックサム）、`E59-v128-set-roundtrip`（複数 global の set→get roundtrip と
global export "g"）、`E59-v128-dce-order`（未使用 get の DCE と連続 set の順序）を
検証する。生成コードは `rt.g_N` の読み書き・global 数値のビット保持初期化・
`@simd.i32x4_const` 初期化・v128 chunk の `@simd` import・未使用 get の削除・
global export の型を静的に検査する。

SIMD S6b は signaling NaN quieting の E60 系 4 ケースを追加する。f32x4/f64x2 の
min/max と ceil/floor/trunc/nearest（6 命令 × 2 形状 = 12 演算）は signaling NaN 入力に
対して quiet bit（f32: bit22 = 0x00400000、f64: bit51 = 0x0008000000000000）の立った
arithmetic NaN を返さなければならない。`E60-quiet-f32x4` / `E60-quiet-f64x2` は sNaN
（0x7FA00000 / 0x7FF4000000000000 等）・qNaN・±0・±inf・subnormal・通常値を
min/max（4/5 入力対）と rounding（5/9 ベクタ）へ与え、結果を整数 lane
（`i32x4.extract_lane` / `i64x2.extract_lane`）として取り出して、NaN lane は quiet bit の
有無で canonical quiet NaN / signaling sentinel へ正規化し、非 NaN lane は生ビットのまま
（±0 の符号・inf・subnormal・通常値）順序依存 i64 チェックサムへ畳む。これにより NaN 性と
quiet bit をビットで確認しつつ payload の target 差（Node engine は min/max の NaN を
canonical 化、MoonBit native は payload を保持）を許容する。qNaN のみの入力への
rounding は exact fold で payload 不変を確認する。`E60-pminpmax-f32x4` /
`E60-pminpmax-f64x2` は pmin/pmax がオペランド選択（sNaN を第 1 オペランドに置いたとき
quiet 化せずそのまま返す）であること、qNaN payload・±0 の ties・大小順序・subnormal を
生ビット exact fold で固定する。pmin/pmax は core simd の `f32x4_pmin/pmax` が JS
target で sNaN を quiet 化するため使わず、`b < a ? b : a` / `b > a ? b : a` を
`@simd.f32x4_lt/gt` + `@simd.v128_bitselect` で実装したヘルパ
`_w2m_pmin_f32x4(a, b)` / `_w2m_pmax_f32x4(a, b)`（f64x2 も同形）へ lower する
（`@simd.f32x4_pmin` 等は生成されない）。生成コードは、対象 12 演算が
`_w2m_quiet_f32x4(@simd.<op>(...))` / `_w2m_quiet_f64x2(@simd.<op>(...))` の 1 let 内
ラップで包まれ、pmin/pmax は quieting で包まず `_w2m_pmin_*` / `_w2m_pmax_*` 呼び出しに
なること、chunk 先頭に shape ごとに quiet → pmin → pmax の順で必要なヘルパ定義だけが
1 個ずつ `///|` 区切り付きで生成されること（重複・欠落・順序違いは不合格）、ヘルパ本体が
quiet bit 定数と `@simd.v128_or_`（pmin/pmax は比較 + `@simd.v128_bitselect`）を含むことを
静的に検査する。E57 の minmax/rounding ケースも生成形のみ S6b のラップ/ヘルパ呼び出しに
変わる（入力・期待値は不変）。ヘルパ不要の E57（splat-lane・arith）ケースには
`_w2m_` ヘルパが生成されないことも検査する。

Phase 7-call は定義関数への直接 `call` の E61 系 9 ケースを追加する。`E61-call-scalar-types`
（i32/i64/f32/f64 引数・戻り値とビット保持）、`E61-call-void-order`（0 結果呼び出しの副作用順序）、
`E61-call-global-mem`（global/memory を触る callee）、`E61-call-recursion`（再帰）、
`E61-call-arg-order`（引数評価順）、`E61-call-unused-result`（未使用結果でも呼び出しを残す）、
`E61-call-trap-unreachable` / `E61-call-trap-oob`（callee の trap 伝播）、`E61-call-v128`（v128 を
運ぶ直接呼び出し）を engine オラクルと比較する。生成コードは同一 chunk・非 override 定義関数への
直接 `f_N(rt, args...)`（cross-chunk/override は `(rt.fn_sig_<sig_id>[<slot>])(rt, args...)`）の
callee/回数、0 結果の式文、未使用結果の `let _ =`、引数順を静的に検査する（Phase 12 で直接 call 化）。

Phase 7-indirect は `call_indirect` の E62 系 9 ケースを追加する。正常系は
`E62-indirect-scalar-types` / `E62-indirect-v128` / `E62-indirect-arg-order` /
`E62-indirect-recursion` / `E62-indirect-callee-global-mem`、trap は
`E62-indirect-trap-oob` / `E62-indirect-trap-oob-neg` / `E62-indirect-trap-uninitialized` /
`E62-indirect-trap-mismatch`。生成コードは OOB の明示 bounds check → `rt.table_get` → 未初期化 abort →
`rt.func_packed` → 型不一致 abort → `(rt.fn_sig_<sid>[_ci_p & 1048575])(rt, args...)` の順序、table/sig 別の回数、
引数順を静的に検査する。

SIMD S7b は v128 メモリのデータ配列束縛（`_w2m_mem_data`）と memory.grow 後の
再読込を検証する E63 系 4 ケースを追加する。当初は SSA IR に MemoryGrow が無かった
ため grow を Legacy フォールバックする callee 側に置いていたが、Phase 7-bulk で
`memory.grow` が SSA 適格になったため、grow callee を含む 3 ケースは strict SSA
（2 関数）へ更新した。
`E63-callfree-loop-v128` は call を含まない v128.load/v128.store ループで、immutable な
`let _w2m_mem_data = rt.mem.data`（再読込なし）を静的に検査し、チェックサムを engine
オラクルと比較する。`E63-grow-call-v128`（直接 call の grow callee 後に新ページへ
v128.store と v128.load、旧ページの v128.load）、`E63-grow-callee-v128`（grow+scalar
store callee 後の caller v128.load(0)）、`E63-indirect-grow-v128`（同じ callee を
call_indirect 経由）は、call/call_indirect 直後の `_w2m_mem_data = rt.mem.data`
再読込を値で検証する（旧 data を掴んだままだと旧ページの値が見えて決定的に不一致）。
生成コードは immutable/mutable 束縛の行数、call 直後の再読込位置、v128 メモリ式が
`_w2m_mem_data` を参照すること、Legacy grow callee の `rt.mem.grow(` / call_indirect の
`rt.table_get` を静的に検査する。E48/E49 の既存生成コード契約もデータ参照先を
`_w2m_mem_data` へ更新する（期待値・意味は不変）。

## 実行

```bash
export PATH="$HOME/.moon/bin:$PATH"
moon run --target native tools/ssa_e2e -- --oracle engine
```

オプション:

| オプション | 既定 | 意味 |
|---|---|---|
| `--oracle <engine>` | `engine` | 参照オラクル。Node 標準 WebAssembly API の `engine` のみ（`wasm5` は未接続） |
| `--self-check` | off | 比較器の有効性検査。期待値 1 ビット改ざんで runner 値比較が不一致になること、runner 出力改ざんでオラクル比較が不一致になること、strict 拒否ケースの期待エラー改ざん、統計期待値（fallback 数・規則別適用回数）と op 名の改ざん、E47/E48/E49 の trap 後メモリ hex と生成コードの境界検査（`check_v128` / `check_bytes` の経由と幅）、E48/E49 の旧 `rt.mem.data` 直書き形の拒否、E51 の生成コード検査（呼び出し名・引数数・shuffle lane 即値 0/15/16/31）、E52 の生成コード検査（実 API 名・引数数・shift 7 回・呼び出し側 `& 7` の禁止）、E53 の生成コード検査（実 API 名・2 引数・呼び出し回数・比較結果の int 化禁止）、E54 の生成コード検査（実 API 名・引数数・shift 7 回・呼び出し側 `& 15` の禁止・q15 の取り違え）、E55 の生成コード検査（実 API 名・引数数・shift 7 回・呼び出し側 `& 31` / `& 63` の禁止・s/u 取り違え・V128 のまま）、E56 の生成コード検査（実 API 名・1 入力/2 入力の引数数・呼び出し回数・s/u と low/high の取り違え・V128 のまま）、E57 の生成コード検査（入れ子括弧引数・replace_lane の `(v, x, lane)` 引数順・extract_lane の lane 分布・呼び出し回数・`.` による型変換禁止）、E58 の生成コード検査（実 API 名・引数数・呼び出し回数・比較/変換結果の int 化禁止・trunc_sat の回避用 `i32x4_splat` / `v128_xor` の回数）、E59 の生成コード検査（global の読み書き順序・未使用 get の DCE・f32/f64 のビット保持初期化・v128 の `@simd.i32x4_const` 初期化と `@simd` import・global export）、E60 の生成コード検査（対象 12 演算の `_w2m_quiet_f32x4` / `_w2m_quiet_f64x2` ラップ・chunk 先頭のヘルパ定義 1 個と順序・`_w2m_quiet_` の余分な出現/二重ラップ禁止・pmin/pmax の比較+bitselect ヘルパ呼び出しと旧 `@simd.f32x4_pmin` 等の非生成・ヘルパ定義の重複/欠落/引数順違反・ヘルパ不要 E57 ケースの `_w2m_` 非生成・ヘルパ本体の quiet bit 定数と `@simd.v128_or_` / bitselect）、E61 の生成コード検査（`(rt.fn_sig_<sig_id>[<slot>])(rt, ...)` の呼び出し欠落・slot 入れ替え・0 結果束縛・引数順入れ替え・`let _ =` 欠落）、E62 の生成コード検査（bounds check/abort 欠落・sig/table 取違え・引数入替・`func_packed` 化け）、E63 の生成コード検査（call-free の immutable/mutable 束縛取り違え・再読込の追加/欠落・`let mut` 欠落・直接 `rt.mem.data` 参照・table_get 欠落）の改ざんを検出できることを確認する（design §11.5） |
| `--work-root <dir>` | `.local/ssa_e2e` | 生成パッケージと作業ファイルの置き場。環境変数 `W2M_SSA_E2E_WORK` でも指定可。workspace 配下を使うこと |
| `-h`, `--help` | | 使い方表示 |

終了コード: `0` = 全ケース成功、`1` = 失敗（セル不一致・self-check 未検出を含む）、`2` = 引数エラー。

出力（決定論的。乱数・時刻・並列実行なし）:

```
PASS E01 (7/7 cells): strict add (5 + 7 = 12)
...
PASS E25 (6/6 cells): strict mutable-local state joins across if (7 * 3 = 21)
PASS E41 (7/7 cells): strict SIMD v128.const/v128.xor/i32x4.extract_lane 3 (0x45454545)
PASS E44 (7/7 cells): strict f32/f64 arithmetic, unary, comparisons and bit rules
PASS E45 (7/7 cells): strict float conversions and reinterpret checksum
PASS E46 (7/7 cells): strict basic load 14 (width/sign/LE/offset/unaligned/float bits)
PASS E47-partial-store-unchanged (9/9 cells): failed partial store does not write memory
PASS E48-load (8/8 cells): strict v128.load 16B (LE/lanes/offset/unaligned)
PASS E48-partial-store-unchanged (10/10 cells): failed 16-byte v128.store does not write memory
PASS E49-extend (13/13 cells): strict v128.load8x8/16x4/32x2 s/u (8B, unaligned, offset)
PASS E49-partial-lane-store-unchanged (10/10 cells): failed v128.store64_lane does not write memory
PASS E51-logic (8/8 cells): strict v128.not/and/andnot/or known bit patterns (i64 checksum)
PASS E51-bitselect (8/8 cells): strict v128.bitselect (a&mask)|(b&~mask) with 8-bit boundary patterns
PASS E51-shuffle (8/8 cells): strict i8x16.shuffle selects lanes 0/15/16/31 from two inputs
PASS E51-swizzle (8/8 cells): strict i8x16.swizzle indices 0..15 and out-of-range (>=16 yields 0)
PASS E52-unary (8/8 cells): strict i8x16.abs/neg/popcnt boundary bytes (i64 checksum)
PASS E52-addsub (8/8 cells): strict i8x16 add/sub wrap and saturating add/sub boundaries (i64 checksum)
PASS E52-minmax-avgr (8/8 cells): strict i8x16 min_s/min_u/max_s/max_u boundaries and avgr_u (i64 checksum)
PASS E52-shift-shl (8/8 cells): strict i8x16.shl counts 0/1/7/8/9/15/255 (mask count & 7)
PASS E52-shift-shr-s (8/8 cells): strict i8x16.shr_s counts 0/1/7/8/9/15/255 (sign extension, count & 7)
PASS E52-shift-shr-u (8/8 cells): strict i8x16.shr_u counts 0/1/7/8/9/15/255 (zero extension, count & 7)
PASS E53-i8x16 (8/8 cells): strict i8x16 eq/ne/lt/gt/le/ge s/u masks at 8-bit boundaries (i64 checksum)
PASS E53-i16x8 (8/8 cells): strict i16x8 eq/ne/lt/gt/le/ge s/u masks at 16-bit boundaries (i64 checksum)
PASS E53-i32x4 (8/8 cells): strict i32x4 eq/ne/lt/gt/le/ge s/u masks at 32-bit boundaries (i64 checksum)
PASS E53-i64x2 (8/8 cells): strict i64x2 eq/ne/lt/gt/le/ge_s signed masks at 64-bit boundaries (i64 checksum)
PASS S-R01-pos (34/34 cells): R01 applies: popcnt of a zero-extended i32 (boundary popcounts)
...
ssa_e2e simplify: cases=60 applied=[bce=1,cse=2,dce=7,r01=3,r02=4,r03=7,r04=13,r05=6,addr=4,expr=20,licm=1,range=2,load-fwd=2,constprop=1,store-elim=1] rejected=[...]
self_check: 1326/1326 tampered cases detected
ssa_e2e: cases=306 fixtures=76 passed=306 failed=0 cells=2868/2868
```

失敗時は `FAIL <ID>: <title>` とセル名（expected/actual 付き）を出す。

### 実測（2026-12-14, Linux, moon 0.1.20261207）

- Phase 2a 時点: `cases=17 fixtures=16 passed=17 failed=0 cells=99/99`、`self_check=33/33`。
- Phase 3 時点: `cases=42 fixtures=40 passed=42 failed=0 cells=290/290`、`self_check=63/63`。
- Phase 4 時点: `cases=42 fixtures=40 passed=42 failed=0 cells=290/290`、`self_check=136/136`。
- Phase 5 時点: `cases=69 fixtures=46 passed=69 failed=0 cells=928/928`、`self_check=244/244`。
- SIMD S1 追加後: `cases=70 fixtures=47 passed=70 failed=0 cells=935/935`、`self_check=247/247`。
- SIMD S2 追加後: `cases=72 fixtures=49 passed=72 failed=0 cells=949/949`（E42/E43 追加。
  self-check は 255 前後）。
- Phase 6 追加後: `cases=79 fixtures=51 passed=79 failed=0 cells=998/998`、
  `self_check=281/281`。E44 系 4 ケース + E45 系 3 ケースを追加（既存 72 ケースは不変）。
- P2-3（trunc 境界の強化）後: `cases=89 fixtures=51 passed=89 failed=0 cells=1068/1068`、
  `self_check=321/321`。E45 系に成功境界 1 + trap 9 ケースを追加（fixture 数は 51 のまま）。
- Phase 7-memory-1 追加後: `cases=109 fixtures=53 passed=109 failed=0 cells=1210/1210`、
  `self_check=402/402`。E46 2 + E47 18 ケースを追加（既存 89 ケースは不変）。
- SIMD S3a 追加後: `cases=121 fixtures=54 passed=121 failed=0 cells=1298/1298`、
  `self_check=453/453`。E48 系 12 ケース（16B load/store/offset、最終有効位置、OOB trap、
  未使用 load/store、評価順、部分 store 不変）を追加（既存 109 ケースは不変）。
  生成パッケージ（E48-load）は native/js/wasm/wasm-gc の全 target で
  `moon check --deny-warn` が通ることも実測済み。
- SIMD S3b 追加後: `cases=153 fixtures=55 passed=153 failed=0 cells=1549/1549`、
  `self_check=586/586`。E49 系 32 ケース（拡張 load 6 + splat 4 + zero 2、lane load/store 8、
  幅ごと（1/2/4/8B）の最終有効位置と 1B 超過 OOB、未使用 trap 保持、addr→vec の評価順、
  lane store→load の順序、OOB lane store の不変）を追加（既存 121 ケースは不変）。
  生成パッケージ（E49-extend / E49-lane-store / E49-partial-lane-store-unchanged）は
  native/js/wasm/wasm-gc の全 target で `moon check --deny-warn` が通ることも実測済み。
- SIMD S4a 追加後: `cases=157 fixtures=56 passed=157 failed=0 cells=1581/1581`、
  `self_check=607/607`。E51 系 4 ケース（logic 5 命令、bitselect、shuffle、swizzle）を
  追加（既存 153 ケースは不変）。生成パッケージ（E51-logic / E51-bitselect /
  E51-shuffle / E51-swizzle）は native/js/wasm/wasm-gc の全 target で
  `moon check --deny-warn` が通ることも実測済み。
- SIMD S4b 追加後: `cases=164 fixtures=58 passed=164 failed=0 cells=1636/1636`、
  `self_check=641/641`。E52 系 6 ケース（unary 3、add/sub と飽和 6、min/max/avgr 5、
  shift 3 × count 7）を追加（既存 158 ケースは不変。既存分の実測は
  `cases=158 fixtures=57 cells=1588/1588`）。生成パッケージ（E52-unary / E52-addsub /
  E52-minmax-avgr / E52-shift-shl / E52-shift-shr-s / E52-shift-shr-u）は
  native/js/wasm/wasm-gc の全 target で `moon check --deny-warn` が通ることも実測済み。
- SIMD S4c 追加後: `cases=168 fixtures=59 passed=168 failed=0 cells=1668/1668`、
  `self_check=663/663`。E53 系 4 ケース（i8x16 10 演算、i16x8 10 演算、i32x4 10 演算、
  i64x2 符号付き 6 演算 × 2 入力対）を追加（既存 164 ケースは不変。既存分の実測は
  `cases=164 fixtures=58 cells=1636/1636`）。生成パッケージ（E53-i8x16 /
  E53-i16x8 / E53-i32x4 / E53-i64x2）は native/js/wasm/wasm-gc の全 target で
  `moon check --deny-warn` が通ることも実測済み。
- SIMD S4d 追加後: `cases=176 fixtures=60 passed=176 failed=0 cells=1732/1732`、
  `self_check=702/702`。E54 系 8 ケース（unary 2、add/sub と飽和 6、min/max/avgr 5、
  mul、q15mulr、shift 3 × count 7）を追加（既存 168 ケースは不変）。
- SIMD S4e 追加後: `cases=189 fixtures=61 passed=189 failed=0 cells=1836/1836`、
  `self_check=774/774`。E55 系 13 ケース（i32x4 unary 2、add/sub、mul、min/max 4、
  shift 3 × count 7、i64x2 unary 2、add/sub、mul、shift 3 × count 7）を追加
  （既存 176 ケースは不変。既存分の実測は
  `cases=176 fixtures=60 cells=1732/1732`）。生成パッケージ（E55 13 ケース）は
  native/js/wasm/wasm-gc の全 target で `moon check --deny-warn` が通ることも実測済み。
- SIMD S4f 追加後: `cases=200 fixtures=62 passed=200 failed=0 cells=1924/1924`、
  `self_check=840/840`。E56 系 11 ケース（narrow 4、extend 12、extmul 12、
  extadd_pairwise 4、dot 1）を追加（既存 189 ケースは不変。既存分の実測は
  `cases=189 fixtures=61 cells=1836/1836`）。生成パッケージ（E56 11 ケース）は
  native/js/wasm/wasm-gc の全 target で `moon check --deny-warn` が通ることも実測済み。
- SIMD S5a 追加後: `cases=208 fixtures=63 passed=208 failed=0 cells=1988/1988`、
  `self_check=885/885`。E57 系 8 ケース（splat/lane f32x4・f64x2 各 1、arith
  f32x4・f64x2 各 1、minmax f32x4・f64x2 各 1、rounding f32x4・f64x2 各 1）を
  追加（既存 200 ケースは不変。既存分の実測は
  `cases=200 fixtures=62 cells=1924/1924`）。生成パッケージ（E57 8 ケース）は
  native/js/wasm/wasm-gc の全 target で `moon check --deny-warn` が通ることも実測済み。
- SIMD S5b 追加後: `cases=216 fixtures=64 passed=216 failed=0 cells=2052/2052`、
  `self_check=928/928`。E58 系 8 ケース（比較 f32x4・f64x2 各 1、demote、promote、
  convert f32x4・f64x2 各 1、trunc_sat f32x4・f64x2 各 1）を追加（既存 208 ケースは
  不変。既存分の実測は `cases=208 fixtures=63 cells=1988/1988`）。生成パッケージ
  （E58 8 ケース）は native/js/wasm/wasm-gc の全 target で `moon check --deny-warn`
  が通ることも実測済み。trunc_sat 2 ケースは MoonBit native --release の
  `@simd.i32x4_trunc_sat_*` 定数伝播バグを避けるため入力のみ実行時化（詳細は
  `docs/simd/constraints.md` と `.local/toolchain-issues/moonbit-native-release-trunc-sat.md`）。
- Phase 7-global 追加後: `cases=222 fixtures=65 passed=222 failed=0 cells=2100/2100`、
  `self_check=965/965`。E59 系 6 ケース（scalar const-get / set-order / bits、v128
  get-simd / set-roundtrip / dce-order）を追加（既存 216 ケースは不変。既存分の
  実測は `cases=216 fixtures=64 cells=2052/2052`）。生成パッケージ（E59 6 ケース）は
  native/js/wasm/wasm-gc の全 target で `moon check --deny-warn` が通ることも実測済み。
- SIMD S6b 追加後: `cases=226 fixtures=66 passed=226 failed=0 cells=2140/2140`、
  `self_check=997/997`。E60 系 4 ケース（quiet f32x4・f64x2 各 1、pminpmax f32x4・f64x2
  各 1）を追加（既存 222 ケースの入力・期待値は不変。E57 8 ケースは S6b のヘルパ契約
  セル +1 で 9 cells/ケース、合計 cells は 2100 → 2140）。生成パッケージ（E60 4 ケース）は
  native/js/wasm/wasm-gc の全 target で `moon check --deny-warn` が通ることも実測済み
  で、4 target の実行結果もすべて Node engine と一致する（pmin/pmax は比較 + bitselect
  ヘルパ経由のため JS target の core simd `f32x4_pmin/pmax` の sNaN quieting の影響を
  受けない）。
- Phase 7-call 追加後: `cases=235 fixtures=67 passed=235 failed=0 cells=2212/2212`、
  `self_check=1035/1035`。E61 系 9 ケース（直接 call: 5 型・void 順序・global/mem・再帰・
  引数順・未使用結果・trap 伝播 2 種・v128）を追加（既存 226 ケースの入力・期待値は不変。
  cells 2140 → 2212、self-check +38）。生成パッケージ（E61 9 ケース）は 4 target の
  `moon check --deny-warn` と Node engine 比較（非 trap 7 ケース、trap 2 種は trap 一致）を実測済み。
- Phase 7-indirect 追加後: `cases=244 fixtures=68 passed=244 failed=0 cells=2284/2284`、
  `self_check=1084/1084`。E62 系 9 ケース（call_indirect: 正常 5・trap 4）を追加（既存 235 ケースの入力・
  期待値は不変。cells 2212 → 2284、self-check +49）。E62 生成パッケージ 9 ケースは 4 target の
  `moon check --deny-warn` と Node engine 比較を実測済み（非 trap 5 ケースは全一致、trap 4 種は全 target で
  非ゼロ終了し種別一致）。
- SIMD S7b 追加後: `cases=248 fixtures=69 passed=248 failed=0 cells=2316/2316`、
  `self_check=1112/1112`。E63 系 4 ケース（call-free v128 メモリループの immutable
  束縛、直接 call の grow callee → caller の新メモリ v128.store/load、grow+scalar store
  callee → caller の v128.load(0)、call_indirect 版）を追加。当時は SSA IR に
  MemoryGrow が無かったため grow は Legacy フォールバックする callee 側に置き、call/call_indirect 直後の
  `_w2m_mem_data = rt.mem.data` 再読込を Node engine オラクルとの値比較で固定する
  （既存ケースの入力・期待値は不変。E63 は各 8 cells で cells 2284 → 2316、self-check +28 =
  新ケースの汎用改ざん検出 +16、E48/E49 の旧 `rt.mem.data` 直書き形拒否 +2、E63 契約の
  改ざん検出 +10）。E48/E49 の生成コード契約はデータ配列の参照先を `_w2m_mem_data` へ
  更新（期待値・意味は不変）。E63 生成パッケージ 4 ケースは native/js/wasm/wasm-gc の
  全 4 target で `moon check --deny-warn` exit 0、実行結果も全 target 一致を実測済み。
- Phase 7-bulk 追加後: `cases=255 fixtures=70 passed=255 failed=0 cells=2365/2365`、
  `self_check=1133/1133`。E64 系 7 ケース（bulk init/data.drop/fill/重なり copy/
  size/grow、OOB trap×3、grow 失敗 -1、同一関数 grow 後 v128 再読込）を追加し、
  E63 の grow callee 3 ケースを strict SSA 2 関数へ更新した。
- Phase 7-ref/table 追加後: `cases=263 fixtures=71 passed=263 failed=0 cells=2421/2421`、
  `self_check=1157/1157`。E65 系 8 ケース（ref.null/ref.is_null、table
  get/set/size/grow/fill/copy+call_indirect、table.init/elem.drop、elem.drop 後 trap、
  table.get/set/fill OOB trap、table.grow 失敗 -1）を追加した。core spec
  （table_get/set/fill/init/copy/grow/size、ref_func/ref_is_null/ref_null、table、
  strict SSA native）は 99 module blocks 中 27 skipped（imports/linking）、
  72/72 runnable modules が Transpile/Compile OK、assert_return 237/237。
  native の assert_trap は `moon test` の `panic` テスト unsupported 問題があるため
  件数を合格根拠にしない（E65 の trap は runner で実行確認）。
- Phase 7-multi 追加後: `cases=266 fixtures=72 passed=266 failed=0 cells=2442/2442`、
  `self_check=1166/1166`。E66 系 3 ケース（多値結果の直接 call、call_indirect、
  片方の結果だけ使用する partial drop）を追加し、`let (v_a, v_b)` / `let (_, v_b)` /
  `let _ = ...` の生成コードを 4 target のビルドと engine オラクルで検証した。
  E48/E49 の代表生成パッケージ（load/store/partial-store/extend/lane-load/lane-store/
  partial-lane-store）も 4 target の `moon check --deny-warn` と実行一致を再確認済み。
- Phase 8 追加後: `cases=273 fixtures=73 passed=273 failed=0 cells=2498/2498`、
  `self_check=1194/1194`。E67 系 7 ケース（atomic load/store、RMW/xchg 42、cmpxchg 7、
  wait/notify/fence、unaligned trap、OOB trap、unshared）を追加した。E67 は shared/unshared
  memory を持つモジュールを Node engine オラクルと比較し、unaligned を `trap:unaligned_atomic`
  に正規化する。
- Phase 8 + Phase 9 統合後: `cases=281 fixtures=74 passed=281 failed=0 cells=2642/2642`、
  `self_check=1226/1226`、`ssa_e2e simplify: cases=35`。S09 の 8 ケース（constprop/cse/dce/range の
  ON/OFF 3 者比較）を追加し、Phase 8 atomic は各パスで安全側に分類される（DCE は kept-trap /
  kept-effect、CSE は effectful-op、constprop は unsupported-op、range は ⊤）。
  簡約 35 ケースの規則別適用回数は `cse=2, dce=7, r01=3, r02=4, r03=7, r04=13, r05=6, range=2, constprop=1`
  （Phase 5 の R 規則 + Phase 9 の独立パス）、不適用理由は 13 種。
- Phase 10 追加後（2026-12-16, Linux, worktree `feat/p10-memloop`）:
  `cases=297 fixtures=75 passed=297 failed=0 cells=2782/2782`、`self_check=1290/1290`、
  `ssa_e2e simplify: cases=51`。S10 の 16 ケース（addr 4・bce 3・load-fwd 4・store-elim 3・
  licm 2）を追加し、`applied=[bce=1,cse=2,dce=7,r01=3,r02=4,r03=7,r04=13,r05=6,addr=4,licm=1,range=2,load-fwd=2,constprop=1,store-elim=1]`。
  S10 の適用件数は `addr=4, bce=1, load-fwd=2, store-elim=1, licm=1`（非適用ケースは 0）、
  不適用理由には `addr:unproven` / `bce:not-provable` / `bce:no-min-memory` /
  `load-fwd:kind-mismatch` / `load-fwd:no-prior` / `store-elim:trap-preserved` /
  `store-elim:observed` / `store-elim:not-overwritten` / `licm:trap` /
  `licm:not-invariant` / `licm:state` が現れる（`licm:memory` は load/store を
  含む一般ケースの分類で、S10 の rejected には現れない）。E47/E48/E49 の OOB/trap 回帰は全セル PASS。
  S10 生成コードの静的計数（`chunk_000/funcs.mbt`、OFF→ON）:
  S-ADDR-pos は `@rt.mem_addr` 1→0 かつ 119→102 bytes、S-ADDR-const-off は `@rt.mem_addr` 1→0
  （`v_0 + 4` 化）かつ 122→109 bytes、S-BCE-pos は `load_i32`→`load_i32_unchecked`（check 1→0）、
  S-LOAD-FWD-pos は `load_i32` 1→0・`@rt.mem_addr` 2→1・180→130 bytes、
  S-STORE-ELIM-pos は `store_i32` 2→1・`@rt.mem_addr` 3→2・270→196 bytes、
  S-LICM-pos は `p_0 + p_0` が `while true` の内側から直前へ移動（IR・bytes はほぼ同一）。
  非適用の反例ケース（S-ADDR-wrap、S-BCE-oob/zero、S-LOAD-FWD-width/alias、
  S-STORE-ELIM-trap/read、S-LICM-trap）は生成コードが OFF と同一または意味保存で、
  OFF/ON/engine の 3 者が一致する。
- Phase 11 追加後（2026-12-16, Linux, worktree `feat/p11-expr`）:
  `cases=306 fixtures=76 passed=306 failed=0 cells=2868/2868`、`self_check=1326/1326`、
  `ssa_e2e simplify: cases=60`。S11 の 9 ケース（S-EXPR-pos / mem / i64-store8 / load-multi /
  trap-order / multi-call / call-once / simd / atomic）を追加し、`expr` の適用件数は
  S11 合計で `expr=20`（pos=4, mem=2, i64-store8=2, load-multi=2, trap-order=0, multi-call=1,
  call-once=3, simd=6, atomic=0）。不適用理由には `expr:memory` / `expr:state` /
  `expr:call` / `expr:global` / `expr:atomic` が現れる。OFF/ON/engine の 3 者比較と
  E47/E48/E49 の trap 回帰は全セル PASS。
  S11 生成コードの静的計数（`chunk_000/funcs.mbt`、OFF→ON、`let v_` 数 / bytes）:
  S-EXPR-pos 4→0 / 141→77、S-EXPR-mem 3→1 / 212→180、
  S-EXPR-i64-store8 2→0 / 187→157（`(p_1 + p_2).to_int()`）、
  S-EXPR-load-multi 4→2 / 253→221、
  S-EXPR-trap-order 4→4 / 341→341（ON=OFF）、S-EXPR-multi-call 1→0 / 219→203、
  S-EXPR-call-once 6→3 / 296→248、S-EXPR-simd 6→0 / 432→336（v128 const 3 + xor 2 +
  extract の描画式は 240 文字超）、S-EXPR-atomic 1→1 / 126→126（ON=OFF）。
  S-EXPR-load-multi は load を store 後に 2 回使うコードで load を複製・移動せず同じ値
  （2 倍）を返し、S-EXPR-call-once は global を +1 する呼び出しを 1 回だけ実行して
  2 を返す（重複評価・副作用の重複/消失の検出）。S-EXPR-trap-order は cond=0 でも
  分岐前の OOB load が trap することを確認する。複数関数モジュール（multi-call /
  call-once）のために、簡約ケースの統計期待関数数はバイト列の関数数から導出する
  （`e2e_simplify_expected_funcs`、1 関数ケースは従来どおり 1 を要求し fallback=0 も維持）。
- 内訳: E01-E67（Phase 1-8 + SIMD S1/S2/S3a/S3b/S4a/S4b/S4c/S4d/S4e/S4f/S5a/S5b/S6b + Phase 7-global/call/indirect/ref/table/bulk/multi + SIMD S7b + Phase 8 atomic、計 246 exec cases。E10 は 3 変種）+ S-*（Phase 5 簡約 27 cases + Phase 9 独立パス 8 cases + Phase 10 最適化 16 cases + Phase 11 式復元 9 cases = 60）。
  E41 は `0xFD` + LEB128 subopcode、lane 即値、16B の `v128.const` を手書き Wasm に含め、
  strict SSA で native 生成・実行して `i32:0x45454545` を engine オラクルと比較する
  （LE の lane 順を逆に実装すると 0x10101010 になるため、16B の LE 解釈と lane 3 選択の両方を固定できる）。
  簡約ケースは 1 ケース = ON/OFF 各 1 ビルド + variant あたり 4 比較セル。
- 2 回連続実行で stdout が完全一致（決定性確認済み）。
- 終了コード実測: 成功 0、work root 異常時の失敗 1、`--oracle wasm5` の引数エラー 2。
- 作業ディレクトリ名は case ID を小文字化する（例 `E10-strict` → `e10_strict`）。

## ケース（fixtures §7.2）

| ID | Wasm | モード | 期待 |
|---|---|---|---|
| E01 | A03: `i32.add` | strict SSA | `OK:i32:0x0000000c` |
| E02 | A02: `i32.const 42` | strict SSA | `OK:i32:0x0000002a` |
| E03 | A07: `x*5+7` | strict SSA | `OK:i32:0x00000020`（x=5） |
| E04 | A11: `i64.const 5` | strict SSA（Phase 4 で適格化） | `OK:i64:0x0000000000000005` |
| E05 | A12: `i64.const -1` | strict SSA（同上） | `OK:i64:0xffffffffffffffff` |
| E06 | A06: 0 引数 0 戻り | strict SSA | `OK:void` |
| E07 | A01: identity | strict SSA | `OK:i32:0x0000002a` |
| E08 | A05: 早期 return | strict SSA | `OK:i32:0x00000006` |
| E09 | A08: `unreachable` | strict SSA | exit≠0、`trap:unreachable` |
| E10-strict | B06: `i32.rem_s` | strict | `TranspileError`（`strict SSA` + `i32.rem_s@2`）、生成物なし |
| E10-fallback | B06: `i32.rem_s` | fallback | `OK:i32:0x00000001`、理由 `i32.rem_s@2` |
| E11 | A13: `local.set`/`local.get` | strict SSA | `OK:i32:0x0000002a` |
| E12 | A14: `local.tee` | strict SSA | `OK:i32:0x0000002a`（2 * 21） |
| E13 | A15: `select` | strict SSA | `OK:i32:0x00000007` |
| E14 | A17: `i32.div_s`（負値） | strict SSA | `OK:i32:0xfffffffd`（-7 / 2） |
| E15 | A17: ゼロ除算 | strict SSA | exit≠0、`trap:divide_by_zero` |
| E16 | A18: `i64.div_s`（負値） | strict SSA | `OK:i64:0xfffffffffffffffd` |
| E21 | 値を返す `if` | strict SSA | `OK:i32:0x0000000a`（c=1, a=5, b=7） |
| E22 | `block` 脱出（`br 0`） | strict SSA | `OK:i32:0x0000002a`（41 + 1） |
| E23 | `loop` の運搬引数 + `br_if` continue | strict SSA | `OK:i32:0x00000008`（5 + 2 + 1） |
| E24 | `br_table` dispatch（default） | strict SSA | `OK:i32:0x0000006b`（7 + 100） |
| E25 | `block` 内の `if` 入れ子 | strict SSA | `OK:i32:0x0000000f`（5 * 3） |
| E26 | 多値ブロック（`TypeIdx` ブロック型） | strict SSA | `OK:i32:0x0000002a`（20 + 22） |
| E27 | `if` 内の早期 return + 到達不能 | strict SSA | `OK:i32:0x00000006`（5 + 1） |
| E28 | `if` 内の unreachable | strict SSA | exit≠0、`trap:unreachable` |
| E29 | 可変 local の state join（if 両枝） | strict SSA | `OK:i32:0x00000015`（c=0, b=7） |
| E30 | 関数ラベルへの `br_if`（条件付き return） | strict SSA | `OK:i32:0x00000005`（c=1, x=5） |
| E31 | `br_table` の関数ラベル / block ラベル混在 | strict SSA | `OK:i32:0x00000005`（sel=0, x=5） |
| E41 | SIMD S1: `v128.const` ×2 → `v128.xor` → `i32x4.extract_lane 3` | strict SSA | `OK:i32:0x45454545`（A xor B の lane 3） |
| E42 | SIMD S2: v128 引数/local.set/local.get/xor/return | strict SSA（runner が呼び出し元） | `OK:i32:0x45454545`（lane 3） |
| E43 | SIMD S2: 整数 lane 23 命令の i64 チェックサム | strict SSA | `OK:i64:0x090076e96735a075` |
| E44 | f32/f64 の二項 14・単項 14・比較 12・定数 2 を i64 チェックサムへ | strict SSA | `OK:i64:0x11064b55cf6928b5` |
| E44-nan-cmp | NaN との比較（eq/lt/... false、ne true） | strict SSA | `OK:i32:0x00000004` |
| E44-nan-f32 | `f32.min(NaN, 1.0)` の NaN 種別 | strict SSA | `OK:nan:f32` |
| E44-nan-f64 | `f64.min(NaN, 1.0)` の NaN 種別 | strict SSA | `OK:nan:f64` |
| E45 | 変換 22 命令（convert/trunc 範囲内/demote/promote/reinterpret） | strict SSA | `OK:i64:0x87d44fc8c2d8969e` |
| E45-nan-trap | `i32.trunc_f32_s(NaN)` の trap | strict SSA | exit≠0、`trap:integer_overflow` |
| E45-range-trap | `i64.trunc_f64_s(1e20)` の範囲外 trap | strict SSA | exit≠0、`trap:integer_overflow` |
| E45-trunc-bounds | trunc の成功境界（`i32.trunc_f32_s(-2^31)`、`i32.trunc_f32_u(0.0)`） | strict SSA | `OK:i64:0xffffffff80000000` |
| E45-trap-i32s-low | `i32.trunc_f32_s(-2147483904.0)`（-2^31 の次の f32） | strict SSA | exit≠0、`trap:integer_overflow` |
| E45-trap-i32u-neg | `i32.trunc_f32_u(-1.0)` | strict SSA | exit≠0、`trap:integer_overflow` |
| E45-trap-i32u-high | `i32.trunc_f32_u(2^32)` | strict SSA | exit≠0、`trap:integer_overflow` |
| E45-trap-i32s-f64-nan | `i32.trunc_f64_s(NaN)` | strict SSA | exit≠0、`trap:integer_overflow` |
| E45-trap-i32s-f64-high | `i32.trunc_f64_s(2^31)` | strict SSA | exit≠0、`trap:integer_overflow` |
| E45-trap-i64s-f32-nan | `i64.trunc_f32_s(NaN)` | strict SSA | exit≠0、`trap:integer_overflow` |
| E45-trap-i64s-f32-high | `i64.trunc_f32_s(2^63)` | strict SSA | exit≠0、`trap:integer_overflow` |
| E45-trap-i64u-f64-neg | `i64.trunc_f64_u(-1.0)` | strict SSA | exit≠0、`trap:integer_overflow` |
| E45-trap-i64u-f64-high | `i64.trunc_f64_u(2^64)` | strict SSA | exit≠0、`trap:integer_overflow` |
| E46 | 基本 load 14（offset/align/非アライン/LE/sign/float bits） | strict SSA | `OK:i64:0xf54a0c59e1bf25a4` |
| E46-store | 基本 store 9（truncate/LE/offset/非アライン/非上書き） | strict SSA | `OK:i64:0x4e50bf1ad8758743` |
| E47-last-valid | 1 page の最終有効位置（65532）の `i32.load` | strict SSA | `OK:i32:0x11223344` |
| E47-oob-one-byte | 65533 の `i32.load`（1B 超過） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E47-last-valid-i64 | 65528 の `i64.load`（最終有効 8B） | strict SSA | `OK:i64:0x1122334455667788` |
| E47-oob-width8 | 65529 の `i64.load`（65529+8 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E47-oob-width2 | 65535 の `i32.load16_u`（65535+2 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E47-oob-offset | `i32.load` offset=65536 | strict SSA | exit≠0、`trap:out_of_bounds` |
| E47-oob-huge-offset | `i32.load` offset=0x80000000（mem_addr 上限） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E47-oob-zero-page | 0 ページメモリへの `i32.load` | strict SSA | exit≠0、`trap:out_of_bounds` |
| E47-partial-store-unchanged | store8 成功後の OOB `i32.store` は書かない | strict SSA | exit≠0、`trap:out_of_bounds` + trap 後メモリ `aabb11dd` |
| E47-store-order | store(0,1) → store(0,2) → load(0) | strict SSA | `OK:i32:0x00000002` |
| E47-load-store-order | store7 → load → store9 → load のチェックサム | strict SSA | `OK:i64:0x0000000000f42430` |
| E47-order-addr-before-val | addr=`1/0`、val=OOB load の store | strict SSA | exit≠0、`trap:divide_by_zero` |
| E47-order-value-before-bounds | addr=65536、val=`1/0` の store | strict SSA | exit≠0、`trap:divide_by_zero` |
| E47-oob-load-unused | OOB load の結果を drop（trap 保持） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E47-oob-store-unused | OOB store の後に load なし（trap 保持） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E47-mem-in-if | if の then で store(0,11)、join 後 load | strict SSA | `OK:i32:0x0000000b`（cond=1） |
| E47-mem-in-if-else | if の else で store(0,22)、join 後 load | strict SSA | `OK:i32:0x00000016`（cond=0） |
| E47-mem-in-loop | loop 本体で store(0,i) を 3 反復、脱出後 load | strict SSA | `OK:i32:0x00000002` |
| E48-load | 16B `v128.load`（LE/lane/offset=7/addr=3/align=2） | strict SSA | `OK:i64:0x000e7bd6f19773f2` |
| E48-store | 16B `v128.store` → `v128.load` roundtrip（非アライン addr=33、非上書き） | strict SSA | `OK:i64:0x00124f17f1ed4eaa` |
| E48-store-offset | 16B `v128.store` offset=16（addr=0 → 実効 16..31）の roundtrip | strict SSA | `OK:i64:0x00246173f72d4a43` |
| E48-last-valid | 1 page の最終有効位置（65520 = byte_len - 16）の `v128.load` | strict SSA | `OK:i32:0x8f8e8d8c` |
| E48-oob-one-byte | 65521 の `v128.load`（16B で 1B 超過） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E48-oob-store | 65521 の `v128.store`（65521+16 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E48-oob-offset-huge | `v128.load` offset=0x80000000（mem_addr 上限） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E48-oob-load-unused | OOB `v128.load` の結果を drop（trap 保持） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E48-oob-store-unused | OOB `v128.store` の後に load なし（trap 保持） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E48-order-addr-before-val | addr=`1/0`、val=OOB `v128.load` の store | strict SSA | exit≠0、`trap:divide_by_zero` |
| E48-load-store-order | `v128.load` → `v128.store`(64) → `v128.load`(64) のチェックサム | strict SSA | `OK:i64:0x0002273b610d8a48` |
| E48-partial-store-unchanged | OOB 16B store は 1 バイトも書かない | strict SSA | exit≠0、`trap:out_of_bounds` + trap 後メモリ `aabbccddeeff11223344556677889900` |
| E49-extend | 拡張 load 6（load8x8/16x4/32x2 s/u、8B・符号/ゼロ拡張、非アライン/offset） | strict SSA | `OK:i64:0x001fceb03c65322a` |
| E49-splat | splat 4（1/2/4/8B を全 lane に複製） | strict SSA | `OK:i64:0x003f576b75f6587e` |
| E49-zero | zero 2（load32/64_zero の上位 lane ゼロ） | strict SSA | `OK:i64:0x002ce5170c46cfae` |
| E49-lane-load | lane load 4（指定 lane のみ更新、他 lane は V のまま、lane 0/最大） | strict SSA | `OK:i64:0x2f081066830e4ccf` |
| E49-lane-store | lane store 4（指定 lane の幅のみ書き換え、前後バイト不変） | strict SSA | `OK:i64:0x0045f0b2fdedc283` |
| E49-last-valid-1 | 65535（byte_len - 1）の `load8_splat` | strict SSA | `OK:i64:0x000000008b3ca360` |
| E49-oob-1 | 65536 の `load8_splat`（1B 超過） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-last-valid-2 | 65534（byte_len - 2）の `load16_splat` | strict SSA | `OK:i64:0x00000045b71d5ce0` |
| E49-oob-2 | 65535 の `load16_splat`（65535+2 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-last-valid-4 | 65532（byte_len - 4）の `load32_zero/splat` | strict SSA | `OK:i64:0x002b928c1f1bd708` |
| E49-oob-4-zero | 65533 の `load32_zero`（65533+4 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-4-splat | 65533 の `load32_splat`（65533+4 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-last-valid-8 | 65528（byte_len - 8）の拡張 load 6 + `load64_splat/zero` | strict SSA | `OK:i64:0x795f824b75652240` |
| E49-oob-8-extend | 65529 の `load8x8_s`（65529+8 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-8-splat | 65529 の `load64_splat`（65529+8 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-8-zero | 65529 の `load64_zero`（65529+8 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-last-valid-lane | lane load/store 4 の最終有効位置（65535/65534/65532/65528） | strict SSA | `OK:i64:0x96dba1564e74a480` |
| E49-oob-lane-load-8 | 65536 の `load8_lane` | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-lane-load-16 | 65535 の `load16_lane`（+2 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-lane-load-32 | 65533 の `load32_lane`（+4 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-lane-load-64 | 65529 の `load64_lane`（+8 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-lane-store-8 | 65536 の `store8_lane` | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-lane-store-16 | 65535 の `store16_lane`（+2 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-lane-store-32 | 65533 の `store32_lane`（+4 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-lane-store-64 | 65529 の `store64_lane`（+8 > 65536） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-lane-store-unused | `store8_lane` offset=0x80000000（未使用でも trap 保持） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-extend-unused | OOB `load8x8_s` の結果を drop（trap 保持） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-oob-offset-huge | `load16x4_u` offset=0x80000000（mem_addr 上限） | strict SSA | exit≠0、`trap:out_of_bounds` |
| E49-order-addr-before-vec | lane store の addr=`1/0`、vec=OOB `load8x8_s` | strict SSA | exit≠0、`trap:divide_by_zero` |
| E49-order-lane-load-addr-before-vec | lane load の addr=`1/0`、vec=OOB `load8_splat` | strict SSA | exit≠0、`trap:divide_by_zero` |
| E49-lane-store-order | `store8_lane`→`i32.load`、`store32_lane`→`i32.load`、`store64_lane`→`v128.load` | strict SSA | `OK:i64:0x001339dc108eae28` |
| E49-partial-lane-store-unchanged | OOB 8B `store64_lane` は 1 バイトも書かない | strict SSA | exit≠0、`trap:out_of_bounds` + trap 後メモリ `aabbccddeeff11223344556677889900` |
| E51-logic | `v128.not` / `v128.and` / `v128.andnot` / `v128.or`（8 ビット境界パターン A/B） | strict SSA | `OK:i64:0xffa1c7d3017d4da7` |
| E51-bitselect | `v128.bitselect` = `(a&c)|(b&~c)`（8 ビット境界マスク C） | strict SSA | `OK:i64:0x061106516bef132b` |
| E51-shuffle | `i8x16.shuffle` 2 入力から lane 0/15/16/31 を選択 + 境界即値 0/31 交互列 | strict SSA | `OK:i64:0xecbeeb1a849bef12` |
| E51-swizzle | `i8x16.swizzle` index 0..15（恒等）と範囲外 index（>=16 は 0） | strict SSA | `OK:i64:0x21bf289ef7cc0cd5` |
| E52-unary | `i8x16.abs` / `i8x16.neg`（-128 wrap）/ `i8x16.popcnt`（0x00/0xFF/0x0F/0x01 など） | strict SSA | `OK:i64:0xb601ed8156d1c43f` |
| E52-addsub | `i8x16.add` / `sub` の wrap、`add_sat_s/u` / `sub_sat_s/u` の飽和境界 | strict SSA | `OK:i64:0x6beb105b57218583` |
| E52-minmax-avgr | `i8x16.min_s/min_u/max_s/max_u` 境界と `avgr_u`（255+255, 1+2, 0+0） | strict SSA | `OK:i64:0x9f100a374bfc19e1` |
| E52-shift-shl | `i8x16.shl` count 0/1/7/8/9/15/255（`count & 7` マスク） | strict SSA | `OK:i64:0xee763427c8411f56` |
| E52-shift-shr-s | `i8x16.shr_s` count 0/1/7/8/9/15/255（符号拡張 + マスク） | strict SSA | `OK:i64:0xc05b9fe8fcaf2a26` |
| E52-shift-shr-u | `i8x16.shr_u` count 0/1/7/8/9/15/255（ゼロ拡張 + マスク） | strict SSA | `OK:i64:0x287d16ea539d7622` |
| E53-i8x16 | i8x16 10 比較（0x00/0x01、0x7F/0x80、0xFF/0x00 の s/u 差、等値、マスク 0xFF/0x00） | strict SSA | `OK:i64:0x5fb9a092475458a0` |
| E53-i16x8 | i16x8 10 比較（0x7FFF/0x8000、0xFFFF/0x0000 の s/u 差、等値、マスク 0xFFFF/0x0000） | strict SSA | `OK:i64:0xc2cc1b7e40c6e450` |
| E53-i32x4 | i32x4 10 比較（0x7FFFFFFF/0x80000000、0xFFFFFFFF/0 の s/u 差、等値、マスク 0xFFFFFFFF/0） | strict SSA | `OK:i64:0xe72177213906fcb8` |
| E53-i64x2 | i64x2 符号付き 6 比較 × 2 入力対（0x7FFF.../0x8000...、-1/0、等値、マスク全 1/0） | strict SSA | `OK:i64:0xd72630df3332c3b8` |
| E54-unary | `i16x8.abs` / `i16x8.neg`（-32768 wrap の境界 lane） | strict SSA | `OK:i64:0x8e6b7db4fb541b04` |
| E54-addsub | `i16x8.add` / `sub` の wrap と `add_sat_s/u` / `sub_sat_s/u` の飽和境界 | strict SSA | `OK:i64:0x04e20e3ea2a0a52b` |
| E54-minmax-avgr | `i16x8.min_s/min_u/max_s/max_u` の s/u 境界と `avgr_u` | strict SSA | `OK:i64:0x019dbea405fed1cc` |
| E54-mul | `i16x8.mul` の i16 下位 16bit wrap（0x8000*2、0x7FFF*0x7FFF 等） | strict SSA | `OK:i64:0x6f0cfb26a6a658dc` |
| E54-q15mulr | `i16x8.q15mulr_sat_s` の丸めと +32767 飽和 | strict SSA | `OK:i64:0x5da71a8cad592df2` |
| E54-shift-shl | `i16x8.shl` count 0/1/8/15/16/17/255（`count & 15` マスク） | strict SSA | `OK:i64:0x87098cdc3e9a57fa` |
| E54-shift-shr-s | `i16x8.shr_s` count 0/1/8/15/16/17/255（符号拡張 + マスク） | strict SSA | `OK:i64:0x3a3c6f0857083c42` |
| E54-shift-shr-u | `i16x8.shr_u` count 0/1/8/15/16/17/255（ゼロ拡張 + マスク） | strict SSA | `OK:i64:0x5e64af41f6bef1b2` |
| E55-i32x4-unary | `i32x4.abs` / `neg`（0x80000000 wrap の境界 lane × 2 入力） | strict SSA | `OK:i64:0xeda127cbd5ad1894` |
| E55-i32x4-addsub | `i32x4.add` / `sub` の 32-bit wrap（0x7FFFFFFF+1、INT_MIN+INT_MIN 等） | strict SSA | `OK:i64:0x3a3a06ef3340ac34` |
| E55-i32x4-mul | `i32x4.mul` の下位 32bit wrap（0x80000000*2、0xFFFFFFFF*0xFFFFFFFF 等） | strict SSA | `OK:i64:0xfedc49a72b6b4836` |
| E55-i32x4-minmax | `i32x4.min_s/min_u/max_s/max_u` の s/u 境界（0x7FFFFFFF/0x80000000、0xFFFFFFFF/0） | strict SSA | `OK:i64:0x74b67ed8bb6e1a5e` |
| E55-i32x4-shift-shl | `i32x4.shl` count 0/1/16/31/32/33/255（`count & 31` マスク） | strict SSA | `OK:i64:0xbdd252256608600a` |
| E55-i32x4-shift-shr-s | `i32x4.shr_s` count 0/1/16/31/32/33/255（符号拡張 + マスク） | strict SSA | `OK:i64:0xd226d501795c0152` |
| E55-i32x4-shift-shr-u | `i32x4.shr_u` count 0/1/16/31/32/33/255（ゼロ拡張 + マスク） | strict SSA | `OK:i64:0xe2019b6948c1c28a` |
| E55-i64x2-unary | `i64x2.abs` / `neg`（0x8000000000000000 wrap の境界 lane × 2 入力） | strict SSA | `OK:i64:0xfece3e1424b6d726` |
| E55-i64x2-addsub | `i64x2.add` / `sub` の 64-bit wrap（0x7FFF...+1、INT64_MIN+INT64_MIN 等） | strict SSA | `OK:i64:0x01341bfe6d1177ac` |
| E55-i64x2-mul | `i64x2.mul` の下位 64bit wrap（0x8000...*2、(-1)*(-1) 等） | strict SSA | `OK:i64:0x6cda3b17e4260fa4` |
| E55-i64x2-shift-shl | `i64x2.shl` count 0/1/32/63/64/65/255（`count & 63` マスク） | strict SSA | `OK:i64:0x61c5ea23067326dc` |
| E55-i64x2-shift-shr-s | `i64x2.shr_s` count 0/1/32/63/64/65/255（符号拡張 + マスク） | strict SSA | `OK:i64:0xe7115782da8ac6bb` |
| E55-i64x2-shift-shr-u | `i64x2.shr_u` count 0/1/32/63/64/65/255（ゼロ拡張 + マスク） | strict SSA | `OK:i64:0x5930d644f1af2b77` |
| E56-narrow-i8x16 | `i8x16.narrow_i16x8_s/u` の飽和境界（127/128/-128/-129、65535→0）と 2 入力連結順 | strict SSA | `OK:i64:0x4992e1208b5ce826` |
| E56-narrow-i16x8 | `i16x8.narrow_i32x4_s/u` の飽和境界（32767/32768/-32768/-32769、65535/65536） | strict SSA | `OK:i64:0xdd42f8dfa234326d` |
| E56-extend-i16x8 | `i16x8.extend_{low,high}_i8x16_{s,u}` の符号/ゼロ拡張 | strict SSA | `OK:i64:0x6c6a5b125418ffba` |
| E56-extend-i32x4 | `i32x4.extend_{low,high}_i16x8_{s,u}` の符号/ゼロ拡張 | strict SSA | `OK:i64:0xdbf885902b688412` |
| E56-extend-i64x2 | `i64x2.extend_{low,high}_i32x4_{s,u}` の符号/ゼロ拡張 | strict SSA | `OK:i64:0x50b316dffe640f6a` |
| E56-extmul-i16x8 | `i16x8.extmul_{low,high}_i8x16_{s,u}`（-128*-128、255*255 等） | strict SSA | `OK:i64:0x78b9b9e20fbeebd6` |
| E56-extmul-i32x4 | `i32x4.extmul_{low,high}_i16x8_{s,u}`（-32768*-32768、65535*65535 等） | strict SSA | `OK:i64:0xb38f7cf1c00ba58c` |
| E56-extmul-i64x2 | `i64x2.extmul_{low,high}_i32x4_{s,u}`（0xFFFFFFFF*0xFFFFFFFF 等） | strict SSA | `OK:i64:0x7d0ff9daa6465412` |
| E56-extadd-i16x8 | `i16x8.extadd_pairwise_i8x16_s/u` の隣接ペア和（255+255、負値） | strict SSA | `OK:i64:0x5efe753886920458` |
| E56-extadd-i32x4 | `i32x4.extadd_pairwise_i16x8_s/u` の隣接ペア和（-32768+-32768 等） | strict SSA | `OK:i64:0x91ef7a77efdd2f0c` |
| E56-dot-i16x8 | `i32x4.dot_i16x8_s` のペア積和（-32768*-32768*2 の wrap、負値） | strict SSA | `OK:i64:0x09c8942f400e615f` |
| E57-splat-lane-f32x4 | f32x4.splat（5 値）・extract_lane 全 lane・replace_lane 全 lane（他 lane 不変） | strict SSA | `OK:i64:0xd17f4d30ce018759` |
| E57-splat-lane-f64x2 | f64x2.splat（5 値）・extract_lane 全 lane・replace_lane lane 0/1（他 lane 不変） | strict SSA | `OK:i64:0x7c944e61386fe187` |
| E57-arith-f32x4 | f32x4.abs/neg/sqrt/add/sub/mul/div（±0・±inf・subnormal・NaN・0 除算） | strict SSA | `OK:i64:0x7df2837dadfd76c1` |
| E57-arith-f64x2 | f64x2.abs/neg/sqrt/add/sub/mul/div（±0・±inf・subnormal・NaN・0 除算） | strict SSA | `OK:i64:0x73be96c231ace436` |
| E57-minmax-f32x4 | f32x4.min/max/pmin/pmax（NaN 順序差 pmin(NaN,1)/pmin(1,NaN)・±0 規則差） | strict SSA | `OK:i64:0xc3bc7e5631800000` |
| E57-minmax-f64x2 | f64x2.min/max/pmin/pmax（NaN 順序差・±0 規則差） | strict SSA | `OK:i64:0xcb30000000000000` |
| E57-rounding-f32x4 | f32x4.ceil/floor/trunc/nearest（0.5 ties-to-even・負値・±0・整数境界・±inf・NaN） | strict SSA | `OK:i64:0xf63facc7898de7dc` |
| E57-rounding-f64x2 | f64x2.ceil/floor/trunc/nearest（0.5 ties-to-even・負値・±0・2^52 境界・±inf・NaN） | strict SSA | `OK:i64:0x1f00000000000000` |
| E58-cmp-f32x4 | f32x4.eq/ne/lt/gt/le/ge（NaN は ne のみ真・±0 の eq 真・大小・subnormal・マスク全ビット 1/0） | strict SSA | `OK:i64:0xb7c805728fee827e` |
| E58-cmp-f64x2 | f64x2.eq/ne/lt/gt/le/ge（NaN は ne のみ真・±0 の eq 真・大小・subnormal・マスク全ビット 1/0） | strict SSA | `OK:i64:0xb880b827a341c9b0` |
| E58-demote-f64x2 | f32x4.demote_f64x2_zero（ties-to-even・subnormal・±0・±inf・NaN・上位 2 lane = 0） | strict SSA | `OK:i64:0x7160f8e8bbb0b58a` |
| E58-promote-f32x4 | f64x2.promote_low_f32x4（下位 2 lane の正確拡張・subnormal・±inf・NaN・上位 2 lane 無視） | strict SSA | `OK:i64:0xa9151cf040000000` |
| E58-convert-f32x4 | f32x4.convert_i32x4_s/u（INT_MIN/INT_MAX・-1・0・1・2^24/2^31/2^32 境界の ties-to-even） | strict SSA | `OK:i64:0x41d3393db1443698` |
| E58-convert-f64x2 | f64x2.convert_low_i32x4_s/u（下位 2 lane のみ変換・INT_MIN/INT_MAX/-1/0/1） | strict SSA | `OK:i64:0xbcc962fede400000` |
| E58-trunc-sat-f32x4 | i32x4.trunc_sat_f32x4_s/u（NaN→0・±inf/範囲外飽和・負値 `_u`→0・小数切り捨て） | strict SSA | `OK:i64:0xcb955d972f8df805` |
| E58-trunc-sat-f64x2 | i32x4.trunc_sat_f64x2_s/u_zero（NaN→0・±inf/範囲外飽和・負値 `_u`→0・小数切り捨て・上位 2 lane = 0） | strict SSA | `OK:i64:0x9ea2d1abe696bbc6` |
| E59-scalar-const-get | i32/i64/f32/f64 global の const 初期化と get（immutable/mutable 混在） | strict SSA | `OK:i64:0x0002be82482df529` |
| E59-scalar-set-order | mutable scalar global の set→get・set/get/set 順序・未使用 get の DCE | strict SSA | `OK:i64:0x0000000000000037` |
| E59-scalar-bits | f32/f64 global の NaN payload・-0.0 のビット保持 init/get/set | strict SSA | `OK:i64:0xc916a54836875e5d` |
| E59-v128-get-simd | v128.const 初期化 global の get → i32x4.add/mul → 4 lane チェックサム | strict SSA | `OK:i64:0x001968ef868b964a` |
| E59-v128-set-roundtrip | 複数 v128 global の set→get roundtrip と global export "g" | strict SSA | `OK:i64:0x00000022d69433b4` |
| E59-v128-dce-order | v128 global の未使用 get DCE と連続 set の順序 | strict SSA | `OK:i64:0x0000000001148940` |
| E60-quiet-f32x4 | f32x4.min/max・ceil/floor/trunc/nearest の sNaN quieting（quiet bit を整数 lane で確認・非 NaN 生ビット・qNaN payload 不変） | strict SSA | `OK:i64:0xe64df822cc58c644` |
| E60-quiet-f64x2 | f64x2.min/max・ceil/floor/trunc/nearest の sNaN quieting（同上） | strict SSA | `OK:i64:0x088cf83934f85528` |
| E60-pminpmax-f32x4 | f32x4.pmin/pmax のオペランド選択（比較+bitselect ヘルパ経由・sNaN 第 1 オペランド未 quiet 化・qNaN payload・±0 ties・大小・subnormal） | strict SSA | `OK:i64:0xcea3b1fae18c33b8` |
| E60-pminpmax-f64x2 | f64x2.pmin/pmax のオペランド選択（同上） | strict SSA | `OK:i64:0xac1ca147f4f5d0ff` |
| E61-call-scalar-types | 直接 call: i32/i64/f32/f64 引数・戻り値とビット保持 | strict SSA | `OK:i64:0x41134567ca3bce06` |
| E61-call-void-order | 直接 call: 0 結果呼び出しと副作用順序 | strict SSA | `OK:i32:0x00000021` |
| E61-call-global-mem | 直接 call: global/memory を触る callee | strict SSA | `OK:i64:0x00000a08d2b3e8d1` |
| E61-call-recursion | 直接 call: 再帰呼び出し | strict SSA | `OK:i64:0x0000000007270e01` |
| E61-call-arg-order | 直接 call: 引数評価順と副作用順 | strict SSA | `OK:i32:0x0009431f` |
| E61-call-unused-result | 直接 call: 未使用結果でも呼び出しを保持 | strict SSA | `OK:i32:0x00000070` |
| E61-call-trap-unreachable | 直接 call: callee の unreachable trap 伝播 | strict SSA | `OK:trap:unreachable` |
| E61-call-trap-oob | 直接 call: callee のメモリ OOB trap 伝播 | strict SSA | `OK:trap:out_of_bounds` |
| E61-call-v128 | 直接 call: v128 を運ぶ引数・戻り値 | strict SSA | `OK:i64:0x0000274caf4574f4` |
| E62-indirect-scalar-types | call_indirect: i32/i64/f32/f64 の引数・戻り値 | strict SSA | `OK:i64:0x410b4567ca3bcca0` |
| E62-indirect-v128 | call_indirect: v128 シグネチャと table 0/1 | strict SSA | `OK:i64:0x0002527bb3985a90` |
| E62-indirect-arg-order | call_indirect: 引数評価順と index 順 | strict SSA | `OK:i32:0x00009e39` |
| E62-indirect-recursion | call_indirect: 再帰（fact/even/odd を index 0/1/2） | strict SSA | `OK:i64:0x0000000000124f81` |
| E62-indirect-callee-global-mem | call_indirect: global/memory を触る callee | strict SSA | `OK:i64:0x0000132375326cdb` |
| E62-indirect-trap-oob | call_indirect: table index OOB trap | strict SSA | `OK:trap:out_of_bounds` |
| E62-indirect-trap-oob-neg | call_indirect: 負の table index trap | strict SSA | `OK:trap:out_of_bounds` |
| E62-indirect-trap-uninitialized | call_indirect: 未初期化要素 trap | strict SSA | `OK:trap:indirect_call_type_mismatch` |
| E62-indirect-trap-mismatch | call_indirect: シグネチャ不一致 trap | strict SSA | `OK:trap:indirect_call_type_mismatch` |

- E04/E05 は Phase 4 で strict SSA の適格命令になったため、strict 経路の native 実行と
  オラクル一致で意味論・ビット保持を固定する。
- E44/E45 の期待値は Node engine の実行結果。非 NaN はビット一致、NaN は種別一致、
  trap は rt ヘルパの文言を `trap:integer_overflow` に正規化して比較する
  （Node engine の "float unrepresentable in integer range" と同じ分類）。
- S-* 51 ケースは Phase 5/9/10 の簡約・独立パス・メモリ/ループ最適化 e2e で、各ケースをパス ON（規則明示）・OFF・engine の
  3 者比較にかけ、`ssa_simplify_applied` / `ssa_simplify_rejected` を assert する。
- E10 は 1 fixture・3 変種（strict 実行、strict 拒否、非 strict フォールバック）。
  サマリの `cases` と `fixtures` が 2 だけずれるのはこのため（E10 のみ 3 変種）。
- trap ケース E09 は生成 runner が `abort("wasm trap: unreachable")` で
  非ゼロ終了することを確認し、stderr 文言から `trap:unreachable` に分類する。

### Phase 5: 簡約（S-*）ケース

| ID | 規則 / 内容 | 期待 applied | variants |
|---|---|---|---|
| S-R01-pos | `wrap_i64(popcnt(zext_u(x)))` → `i32.popcnt(x)` | 1 | 8（popcount 境界） |
| S-R01-neg | 任意 i64 の popcnt は不適用（`r01:popcnt-operand-not-zero-extended-i32`） | 0 | 4 |
| S-R01-neg-s | 符号拡張 i32 の popcnt は不適用（同上） | 0 | 6 |
| S-R02-pos | `wrap(extend_s/u(x))` → x（2 回適用） | 2 | 6 |
| S-R02-neg | i64→i64 の `extend8_s` は不適用（`r02:in-width-extend`） | 0 | 6 |
| S-R03-pos-cmp | `eqz(lt_s)` → `ge_s` | 1 | 7 |
| S-R03-pos-xor | `eqz(xor(x,-1))` → `x == -1` | 1 | 5 |
| S-R03-pos-double-eqz | `eqz(eqz(lt_s))` → `lt_s`（2 回適用） | 2 | 7 |
| S-R03-pos-double-xor-i32 | i32 の二重 complement → 元の値 | 1 | 5 |
| S-R03-pos-double-xor-i64 | i64 の二重 complement → 元の値 | 1 | 5 |
| S-R03-neg | 定数なしの nested eqz / xor は不適用（2 理由） | 0 | 8 |
| S-R04-pos-const | 定数シフト量 0/32/64 → 左辺 | 3 | 6 |
| S-R04-pos-mask-i64 | `shl(a, n & 63)` → `shl(a, n)` | 1 | 7（n=64/65/-1） |
| S-R04-pos-mask-i32 | `shl(a, n & 31)` → `shl(a, n)` | 1 | 7（n=32/63/64/65/-1） |
| S-R04-pos-ext | `shl/shr_s/shr_u` × `extend_s/u(wrap(y))` の 6 形 | 6 | 11（0,1,31,32,63,64,65,-1,2^32,i64.min） |
| S-R04-neg | 非ゼロ定数・`&32` マスク・wrap なし拡張は不適用 | 0 | 6 |
| S-R05-pos-ext | `extend_u(wrap(extend_u(x)))` → `extend_u(x)` | 1 | 6 |
| S-R05-pos-and | `extend_u(wrap(x & 0xffffffff))` → 元の値 | 1 | 7 |
| S-R05-pos-shr | `extend_u(wrap(x >>u 32))` → 元の値 | 1 | 6 |
| S-R05-pos-popcnt | `extend_u(wrap(popcnt(x)))` → 元の値 | 1 | 5 |
| S-R05-neg | 任意 i64 は上記 32bit 未証明で不適用 | 0 | 5 |
| S-R05-neg-const | `i64.const -1` / `2^32` は不適用 | 0 | 1 |
| S-R01-trap | R01 の入力に `i32.div_s(7,0)` → trap 保存 | 1 | 1 |
| S-R02-trap | R02 の extend/wrap 鎖の div trap → trap 保存 | 1 | 1 |
| S-R04-trap | R04 のシフト量の `i64.div_s(7,0)` → trap 保存 | 1 | 1 |
| S-R05-trap | R05 の証明対象 `extend_u(i32.div_s(7,0))` → trap 保存 | 1 | 1 |
| S-ALL | 全規則 ON（各規則 1 回・相互作用なし） | 1 each | 8 |
| S-CONSTPROP-pos | `i64.const 7 * 5` を折り畳み、引数 x を足す | 1 | 5（x=0/1/-1/i32.min/0x12345678） |
| S-CONSTPROP-trap | 定数 `7 / 0` は trap するので折り畳まない | 0 | 1（trap:divide_by_zero） |
| S-CSE-pos | 重複した `i32.add` と `extend_u` を統合 | 2 | 6（和の境界・ラップ） |
| S-CSE-neg | 重複した `i32.div_s` は trap し得るので統合しない | 0 | 4（負値の切り捨て） |
| S-DCE-pos | drop された純粋チエーン（drop 2 + 定義 4）を削除 | 6 | 4（x を返す） |
| S-DCE-trap | drop だけを消し、`x / 0` の trap は保存 | 1 | 1（trap:divide_by_zero） |
| S-RANGE-pos | `x & 0x0f` と `extend_i32_u` の範囲（IR 不変） | 2 | 6（境界マスク値） |
| S-RANGE-neg | 不明な `i64.mul` は範囲を確定できない（IR 不変） | 0 | 5（i64 ラップ乗算） |
| S-ADDR-pos | offset=0 の checked i32.load で `mem_addr` を省略（addr=1、IR 不変） | 1 | 3（addr=0/4/8） |
| S-ADDR-oob | `mem_addr` 省略後も checked wrapper の OOB trap を保持（0x7ffffff1） | 1 | 1（trap:out_of_bounds） |
| S-ADDR-const-off | const 0 + offset 4 を `v + 4` へ即値化 | 1 | 1 |
| S-ADDR-wrap | 不明 addr + offset 4 は u32 wrap/trap を保存し即値化しない | 0 | 1（0xfffffffc で trap） |
| S-BCE-pos | const 0 への 4B load は min 1 page で BCE 証明し check を省略 | 1 | 1 |
| S-BCE-oob | const 65534 + 4B は BCE せず OOB trap を保持（addr のみ 1） | addr=1,bce=0 | 1（trap:out_of_bounds） |
| S-BCE-zero | 0 page メモリは下限 0 のため BCE しない | 0 | 1（trap:out_of_bounds） |
| S-LOAD-FWD-pos | store i32 42 → 同アドレス/同幅 load を値へ転送 | 1 | 3（addr=0/4/65532） |
| S-LOAD-FWD-trap | load 転送後も store の OOB trap を保持 | 1 | 1（65534 で trap） |
| S-LOAD-FWD-width | i32.store → i32.load8_u は幅/拡張違いで転送しない | 0 | 3（部分幅の値） |
| S-LOAD-FWD-alias | addr+2 への重なり store を跨いで転送しない | 0 | 2（0x77883344 / 0x0c0d0304） |
| S-STORE-ELIM-pos | const 0 への同幅 2 連続 store の先行を除去 | 1 | 1（2） |
| S-STORE-ELIM-trap | OOB になり得る 2 連続 store は除去しない | 0 | 1（trap:out_of_bounds） |
| S-STORE-ELIM-read | 間に load がある store は観測され得るので除去しない | 0 | 1（42） |
| S-LICM-pos | loop 内の不変 `n+n` を while 外へ hoist（n=0 の zero-trip 含む） | 1 | 4（n=0/1/2/5 → 0/2/8/50 = 2n^2） |
| S-LICM-trap | trap し得る `x / d` は guard を越えて hoist しない | 0 | 2（cond=1,d=0 でも trap しない） |
| S-EXPR-pos | 単一使用の純粋連鎖 `x*5+7` を展開（IR 不変） | 4 | 3（x=0/5/-1） |
| S-EXPR-mem | store の値の純粋式だけ展開し store→load 順序を保存 | 2 | 3 |
| S-EXPR-i64-store8 | `i64.add` を `i64.store8` の値へ展開。`(p_1 + p_2).to_int()` の括弧付き描画を固定 | 2 | 2（addr=0/1） |
| S-EXPR-load-multi | load を store 後に 2 回使っても複製・移動しない | 2 | 2（addr=0/4） |
| S-EXPR-trap-order | if の前の OOB load を then 枝へ遅らせない | 0 | 1（trap:out_of_bounds） |
| S-EXPR-multi-call | 多値結果 (x,x) の call を展開せず add のみ展開 | 1 | 2（x=5/-1） |
| S-EXPR-call-once | global を +1 する call を 1 回だけ実行（複製なし） | 3 | 1（結果 2） |
| S-EXPR-simd | v128 const 3 + xor 2 + extract。240 文字超でも展開 | 6 | 1（0x55555555） |
| S-EXPR-atomic | shared memory の atomic load は単一使用でも展開しない | 0 | 2（addr=0/4） |

- 適用回数は `SsaOptions.simplify` に指定した規則の `ssa_simplify_applied` を
  ON 実行で、全規則 0 を OFF 実行で assert する。`S-ALL` だけは 5 規則すべて。
  Phase 9 の `S-CONSTPROP-*` / `S-CSE-*` / `S-DCE-*` / `S-RANGE-*`、Phase 10 の
  S-ADDR-* / S-BCE-* / S-LOAD-FWD-* / S-STORE-ELIM-* / S-LICM-*、Phase 11 の
  S-EXPR-* は基本的に 1 パスだけを
  有効化し（S-BCE-oob は `addr` と `bce` の独立性確認のため 2 規則）、期待値 0 の
  ケースも `expected_applied` にキーを 0 で明示する（`on-ssa-stats` の合計検査と
  self-check のため）。
- 非適用ケースは `ssa_simplify_rejected` の理由キー（`rNN:<reason>`）も ON で assert
  する（`S-ALL` の rejected は空）。
- 統計配列の順序は `String::compare`（短い順→文字コード順 = shortlex）で固定する
  （Map の反復順に依存しない）。
- 入力境界は 0, 1, 31, 32, 63, 64, 65, -1, i32.min, i64.min, 2^32 と負の左辺を含む。
  各ケースの variant は同一生成パッケージを runner 内で順に呼ぶ。

## 実行契約（fixtures §7.1）

1 ケースにつき 1 生成パッケージ・native のみ・1 回実行。手順:

1. 手書き Wasm（`wasm_fixtures.mbt`、fixtures §1.1 のセクション配列記法）を
   `input.wasm` に書く。
2. Node engine オラクルで元 Wasm を実行し、期待値を独立に取得
   （JSON: `{status, value, host_calls}`。`value` は
   `i32:0x%08x` / `i64:0x%016x` / `void` / `trap:<kind>`）。
3. `transpile_with_ssa(m, cfg, {mode: SsaOn, strict})`。strict ケースは
   `ssa_functions == 対象関数数` かつ `ssa_fallback_functions == 0` を断言。
   fallback ケースは `ssa_functions == 0` かつ理由キーを断言。
4. `out.files`（+ `data_bin`）を生成ディレクトリへ全書き出し。
5. `runner/moon.pkg`（`<mod>/boot` を import）と `runner/main.mbt` を生成。
   runner は `@boot.Module::new()` と export 名呼び出し（`m.f(...)`）だけを使う。
6. `moon build --target native --release runner` を生成ディレクトリ内で実行。
7. `_build/native/release/build/runner/runner.exe` を実行し、stdout の
   `OK:` 行または trap 分類を期待値・オラクルと比較する。

Phase 5/9/10 の `S-*` ケースは上記の 1-2 に加えて、同じ Wasm を簡約 OFF（`simplify: []`）と
ON（`simplify: [<規則>]`）の 2 通りで transpile し、それぞれ別ディレクトリへ
生成パッケージを書き出す（1 ケース 2 ビルド）。variant は runner 内で順に呼び、
各 variant について ON・OFF・オラクルの status/value を三者一致させる。
trap variant は runner が途中終了するため 1 ケース 1 variant に限る。

セル（検査単位）:

| セル | 内容 |
|---|---|
| `ssa-stats` | strict の統計断言（関数数・フォールバック数・理由キー） |
| `oracle-expectation` | オラクル結果が静的期待値と一致 |
| `write-package` | 生成パッケージ全ファイル + data.bin の書き出し |
| `runner-build` | native release ビルド成功 |
| `runner-value` | runner 出力が静的期待値と一致 |
| `differential` | runner 出力がオラクルと完全一致（status/value/host_calls） |

strict 拒否ケースは 3 セル（TranspileError 発生・メッセージ照合・生成物なし）。

Phase 5/9/10 の `S-*` ケースは以下を追加で検査する（1 ケース = 2 + 4 × variants セル）:

| セル | 内容 |
|---|---|
| `off-ssa-stats` | OFF の SSA 関数数・fallback 0・適用/不適用とも 0 |
| `on-ssa-stats` | ON の規則別適用回数が期待値と一致（合計も一致） |
| `off-value` | OFF の variant 結果が静的期待値と一致 |
| `on-value` | ON の variant 結果が静的期待値と一致 |
| `differential` | ON = OFF = オラクル（status/value） |

## オラクル JSON 契約

`tools/roundtrip/oracles.mbt` の `run_node_engine_single` と同じ語彙
（design §15-7 により Phase 1 は局所実装。共有化は Phase 2 の独立 PR）:

```json
{"status":"ok","value":"i32:0x0000002a","host_calls":0}
{"status":"ok","value":"f64:0x3ff8000000000000","host_calls":0}
{"status":"ok","value":"nan:f32","host_calls":0}
{"status":"trap","value":"trap:unreachable","host_calls":0}
```

- `i32` は unsigned 32-bit ビット、`i64` は `BigInt.asUintN(64, ...)` の 16 桁 hex。
- Phase 6 の `f32`/`f64` は `DataView` で IEEE 754 のビットを 8/16 桁 hex にする。
  NaN は `nan:f32`/`nan:f64`（payload が非決定のため種別のみ比較）。
- trap 分類は `tools/roundtrip` の `classify_mbt_runtime` と同一名。
- ホスト呼び出し `host_calls` は現在の fixture では常に 0。

## Phase 7-bulk（E64）

E64 は Phase 7-bulk の 6 命令（`memory.size` / `memory.grow` / `memory.init` /
`data.drop` / `memory.copy` / `memory.fill`）を strict SSA で実行検証する。
passive data segment 付きのモジュールで、`memory.init` → `data.drop` →
`memory.fill` → 重なりあり `memory.copy` → `i32.load` → `memory.size`/
`memory.grow` の成功経路、`memory.init` の data 範囲外 trap、`data.drop` 後の
`memory.init` trap、最終有効位置と末尾ちょうど（65536）での長さ 0 copy/fill 成功、
1 バイト超過 `memory.copy` trap、同一関数内 `memory.grow` 後の新ページへの
`v128.store`/`v128.load`（`_w2m_mem_data` 再読込）、max 到達時の `memory.grow`
が trap せず -1 を返すことを engine オラクルと比較する。

## Phase 7-ref/table（E65）

E65 は参照型命令（`ref.null` / `ref.is_null`）と table 命令（`table.get` /
`table.set` / `table.size` / `table.grow` / `table.fill` / `table.copy` /
`table.init` / `elem.drop`）を strict SSA で実行検証する。`E65-ref-null-func-isnull`
は funcref/externref の null 判定、`E65-table-ops` は null table への
get/set/size/grow/fill/copy と `call_indirect` の結果和（69）、
`E65-table-init-elem-drop` は passive elem からの table.init と elem.drop（12）、
`E65-elem-drop-trap` は drop 済みセグメントへの table.init trap、
`E65-table-get-oob-trap` / `E65-table-set-oob-trap` / `E65-table-fill-oob-trap` は
table OOB trap、`E65-table-grow-fail` は max 到達時の grow が trap せず -1 を返すことを
engine オラクルと比較する。

## Phase 7-multi（E66）

E66 は多値結果の呼び出しを strict SSA で実行検証する。e2e runner の `OK:` 形式は
export 関数の戻り値多値に未対応のため、export する `f` は i32 を返し、その内部で
多値結果の callee を呼ぶ形にしている。

- `E66-multi-call-direct`: `(i32)->(i32,i32)` の callee を直接 call し、タプル分解 let で
  2 結果を受け取って加算する（31）。
- `E66-multi-call-indirect`: `()->(i32,i32)` の callee を `call_indirect` で呼び、2 結果を
  タプル分解 let で受け取って加算する（7）。
- `E66-multi-partial-drop`: callee の 2 結果のうち片方だけを使用し、不要な結果を `_`
  パターンで捨てる（5）。

export 関数自身が多値結果を返すケースは core spec（`call` / `func` 等）と root wbtest B11 で
検証する。

## Phase 8（E67: atomic 67 命令）

E67 は threads proposal の atomic 67 命令を strict SSA で実行検証する。67 命令は
SIMD 236 命令とは別集計で、次の 7 ケースに分けて Node engine オラクルと比較する。
すべて strict SSA（fallback 0）で生成し、生成コードが `rt.mem.atomic_*` を直接呼ぶこと
（Legacy フォールバックなし）を静的検査する。

- `E67-atomic-load-store`: shared memory（flags=0x03、min=1、max=4、export "memory"）で
  atomic load 7・store 7 を実行。data 64B、addr=i*8 + memarg offset=8。i64 sub-width store の
  `.to_int()` 切り詰めと、store 後の load を i64 チェックサムへ累積する。
- `E67-atomic-rmw`: shared memory 上で RMW/xchg 42 命令（6 演算 × 7 形状）を実行し、
  各命令の旧値と直後の load（新値）を累積する。i64 8/16 ビットの `.to_int()` /
  `.to_int64()` 変換を確認する。
- `E67-atomic-cmpxchg`: shared memory 上で cmpxchg 7 命令を一致→置換・不一致→不変の
  2 回ずつ実行する。sub-width の expected マスク（上位ビット付き）と replacement 切り詰めを
  含み、戻り値と最終 load を累積する。
- `E67-atomic-wait-notify-fence`: shared memory 上で wait32/wait64 の not-equal（1）と
  equal+timeout（2）、notify（0）、fence を実行し、合計 6 を返す。wait は既存 Legacy
  runtime と同じくブロックせず 1/2 を返す（timeout は 1000ns、Node も 2 を返す）。
- `E67-atomic-trap-unaligned`: memarg align=2 は妥当だが実効アドレス addr=2 が 4 の倍数で
  ない i32.atomic.load を実行し、runtime の `wasm trap: unaligned atomic` と Node の
  `operation does not support unaligned accesses` を `trap:unaligned_atomic` として比較する。
  trap 分類は oracle.mbt の `classifyTrap` と runner の `oracle_classify_runner` の両方に
  追加した。
- `E67-atomic-trap-oob`: shared memory 1 ページの範囲外 addr=65536 で i32.atomic.load を
  実行し、`trap:out_of_bounds` を比較する。
- `E67-atomic-unshared`: unshared memory 上で atomic load/store/rmw/cmpxchg/notify/fence を
  実行し、Node engine と結果を比較する（threads 仕様は shared を検証条件にしない）。
  wait は unshared で Node が trap する一方、既存 Legacy runtime は trap しない
  既知差異（Q3/Q17）があるため、このケースには含めない。

shared memory の生成コードは `rt/runtime.mbt` の `pub const MEM_SHARED : Bool = true`
（unshared は false）を持つ。E67 の静的検査（`e2e_e67_generated_ok`）は以下を固定する:
`rt.mem.atomic_*` 呼び出し、`_w2m_mem_data` 束縛を出さないこと、i64 sub-width の
`.to_int()` / `.to_int64()`、wait/notify/fence の呼び出し、trap 系の
`wasm trap: unaligned atomic` ガード。

## 既知の制約

- **Node.js が必要**（`node` が PATH 上にあること）。オラクルは Phase 1 で
  `engine` のみ。
- **POSIX のみ（Linux/macOS）**。Windows は対象外。理由: 依存する
  `tools/sys` は `ffi.c` の POSIX API（`fork`/`exec`/`waitpid`/`mkdir` 等）で
  実装されており Windows 用スタブがない。また Phase 1 PR の CI
  (`stable_check.yml`) は Linux/macOS ランナーのみを対象に step を追加する
  （CI 配線は Root が PR で行う）。
- 生成パッケージのビルドは E ケースが 1 回、S ケースが ON/OFF の 2 回
  （Phase 6 P2-3 時点で 62 + 27×2 = 116 回）。fixtures §7.1.6 の「1 fixture 1 生成パッケージ」を守るため
  ON/OFF 以外の統合はしない。
- work root の既定は cwd 相対 `.local/ssa_e2e`。worktree から実行する場合は
  `--work-root /path/to/wasm2moon/.local/ssa_e2e` のようにリポジトリ外
  共有ディレクトリを指定し、`git status` を汚さないこと。
- 関数結果は Phase 7-multi で多値対応になったが、e2e runner/オラクルの `OK:` 形式は
  export 関数の多値戻り値に未対応のため、E 系では多値 callee を内部で呼ぶ i32 戻り関数で
  検証する（export 多値は core spec と root wbtest で検証）。関数内ブロックの多値（E22 の
  `block (result i32 i32)`）も SSA で lower する。f32/f64 は Phase 6 で適格（E44/E45）。
  参照型（funcref/externref）と table 命令は Phase 7-ref/table で適格（E65）。imported
  関数・global・table も SSA 適格だが、E 系のオラクルはクロスモジュール linking を行わず、
  生成コード文字列の確認と単体テストで固定する（ホストからの値注入は未実装。spec_runner の
  linking skip も既知）。

## 再現

```bash
cd <repo>   # 例: .worktrees/ssa-impl
export PATH="$HOME/.moon/bin:$PATH"

# e2e（fixtures E + Phase 5 S-* の 3 者比較）
moon run --target native tools/ssa_e2e --target-dir /path/to/shared/.local/build/differential \
  -- --oracle engine --work-root /path/to/shared/.local/ssa_e2e --self-check

# root の fixture A/B/D と golden
moon test --target native -p f4ah6o/wasm2moon \
  --target-dir /path/to/shared/.local/build/differential
```
