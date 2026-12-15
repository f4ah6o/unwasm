# MoonBit 側の制約と V128 表現候補（S0）

- 目的: S1 以降で `v128` をどう表現し、どこまで MoonBit の組み込みに頼れるかを固定する。
- 確認環境: `moon 0.1.20261207 (454d7df 2026-12-07)` / `moonc v1.0.0-rc2+ca74ebe6d (2026-12-04)`
  / Node.js `v26.15.0` / Linux x86_64
- 確認日: 2026-12-14
- **重要**: 以下は MoonBit の *ライブラリ / バックエンド* の能力確認である。
  wasm2moon の SIMD 実装状況ではない（S0 時点の実装は 0 命令、`inventory.md` 参照）。

## 1. 結論（要約）

1. この MoonBit 版には **組み込みの `V128` 型**と、実験的な `moonbitlang/core/simd` パッケージがある。
   `V128` は `builtin` の公開型（`pub type V128`）で、`Eq` / `Show` / `Debug` を持つ。
2. `core/simd` は **標準固定幅 SIMD 236 命令のうち 235 命令に同名相当の関数**を持ち、
   残る `v128.const` も型別 const コンストラクタ 6 種で表現できる（合計 236/236）。
3. `V128` / `core/simd` は **native / js / wasm / wasm-gc の全バックエンドでコンパイル・実行**できた。
   ただし API は `#internal(experimental)` で、`moon check --deny-warn` には
   `allow-experimental-packages` と警告抑制の設定が必要。
4. native は実際の SSE2 命令（例: `i32x4_add` → `paddd`）を生成する。wasm は実際の
   Wasm SIMD（`v128.const` / `i32x4.add` 等）を生成する。js は BigInt エミュレーション。
5. C FFI（`extern "C"`）は **native 専用**。js / wasm バックエンドではコンパイルエラー。
   `V128` を直接 FFI 境界に渡す保証は確認できていない。
6. S1 の第一候補は **A. 組み込み `V128` + `@simd` を、生成パッケージ内の薄いラッパー経由で使う**。
   次点は B. `(UInt64, UInt64)` ペア。C. `Bytes` と D. C FFI は値表現としては非推奨
   （D は native 専用の性能実験用）。

### 1.1 MoonBit の整数・バイト型（128bit を組むための素材）

実測（`moon run --target native`、`moon 0.1.20261207`）:

```text
Int 1<<31 = -2147483648          # Int は 32-bit signed
Int64 1<<63 = -9223372036854775808  # Int64 は 64-bit signed
UInt64 max = 18446744073709551615   # UInt64 は 64-bit unsigned
UInt max = 4294967295               # UInt は 32-bit unsigned
Byte 0xFF = 255                     # Byte は 8-bit unsigned
```

| 型 | 幅 | 用途 |
|---|---:|---|
| `Int` / `UInt` | 32 bit | wasm i32 の既定表現。lane 演算の引数 |
| `Int64` / `UInt64` | 64 bit | wasm i64、V128 の lo/hi ワード |
| `Byte` | 8 bit | v128 の生バイト、メモリ |
| `FixedArray[Byte]` | 可変・連続 | `@simd.v128_load/store` のメモリ引数。16B の生値も保持可能 |
| `Bytes` | 不変・連続 | 定数バイト列。V128 の可変値には向かない |
| `FixedArray[V128]` | 可変・連続 | V128 値の配列（S0 プローブで動作確認） |

128bit の表現候補:

| 表現 | 128bit の持ち方 | 備考 |
|---|---|---|
| `V128` | コンパイラ組み込み | lane 0 は `%v128.lo` の最下位バイト。wasm の little-endian と一致 |
| `(UInt64, UInt64)` / `struct {lo, hi}` | 2 ワード | 等値・ハッシュ・dump を自前で定義できる。B 案の基礎 |
| `FixedArray[UInt64]` (len 2) | 2 ワード | 可変だがヒープ確保。値の等価性は自前 |
| `FixedArray[Byte]` (len 16) | 16 バイト | メモリ表現と同一。演算ごとに load/store が必要 |
| `Bytes` (len 16) | 16 バイト不変 | 定数には使えるが、値の更新には向かない |

`v128.const` の 16 バイトは、wasm の little-endian に従って 4 個の `UInt32` として読み、
`@simd.i32x4_const(w0, w1, w2, w3)` に渡せば **ビットを保持**できる（NaN payload も含む）。

## 2. `V128` 型と `core/simd` の実測

### 2.1 `V128` は builtin の公開型

```text
$ grep -n 'V128' ~/.moon/lib/core/builtin/pkg.generated.mbti
645:pub type V128
646:pub impl Eq for V128
647:pub impl Show for V128
```

- `Hash` / `Compare` は **無い**。`V128` を `Map` のキーにできない。
  CSE のキーには `(UInt64, UInt64)` などへ分解する必要がある。
- `Debug` は `~/.moon/lib/core/debug/v128.mbt` にあり、2×64bit の hex で表示する。
- `~/.moon/lib/core/simd/v128.mbt` に `%v128.make` / `%v128.lo` / `%v128.hi` の
  内部 intrinsic がある（`fn make(lo : UInt64, hi : UInt64) -> V128` は private）。

### 2.2 `core/simd` の API 範囲

```text
$ grep -h '^pub fn' ~/.moon/lib/core/simd/*.mbt | wc -l
262
$ python3 tools/simd_spec/scan_moonbit_simd.py
mapped 236 opcodes; missing 0: []
```

- 236 命令のうち 235 は mnemonic の `.` を `_` にした同名関数が存在する。
  例外は `v128.and` → `v128_and_`、`v128.or` → `v128_or_`（MoonBit の予約語回避）。
- `v128.const` は単一関数ではなく、`i8x16_const` / `i16x8_const` / `i32x4_const` /
  `i64x2_const` / `f32x4_const` / `f64x2_const` で表現する。
- 236 命令 → MoonBit API の全対応表: `tools/simd_spec/moonbit_api.tsv`。
- 262 関数には Relaxed SIMD 用・補助 lane 関数・private helper も含まれる。
  **標準 236 命令の範囲では 236/236 が表現可能**という意味であり、wasm2moon が対応済みという意味ではない。

### 2.3 シグネチャの注意点

| 項目 | 実測 | 生成コード側の対応 |
|---|---|---|
| `v128.const` | 型別 const コンストラクタのみ | 16 バイトを `i32x4_const(4×UInt32)` でビット保持するのが安全（NaN payload も保持） |
| `i8x16.extract_lane_s` | `-> UInt32`（符号拡張済みビット） | 例: `0xFF` lane → `4294967295`。`Int32` へはビット再解釈で変換 |
| `i16x8.extract_lane_s` | `-> UInt32` | 同上 |
| `i32x4.extract_lane` | `-> UInt32` | `Int32` へビット再解釈 |
| `i64x2.extract_lane` | `-> UInt64` | `Int64` へビット再解釈 |
| `f32x4.extract_lane` / `f64x2.extract_lane` | `-> Float` / `-> Double` | そのまま |
| `*.splat` | 引数は `Byte` / `UInt16` / `UInt32` / `UInt64` / `Float` / `Double` | 入力型に合わせて変換 |
| `*.all_true` / `v128.any_true` | `-> Bool` | wasm の i32 0/1 へ変換 |
| `*.bitmask` | `-> Int32` | そのまま i32 |
| `i8x16.shuffle` | `value, other, i0..i15 : Int32` の 18 引数 | 16 個の lane index を定数引数として渡す |
| `*.shl` / `shr_s` / `shr_u` | `shift : Int32` | ライブラリ側で `shift & (width-1)` 済み（例: `i8x16_shl` は `shift & 7`） |
| `v128.load*` / `v128.store*` | `FixedArray[Byte]` + `Int32 offset` | 境界検査は呼び出し側。`unsafe_get`/`unsafe_set` ベース |
| `v128.bitselect` | `(value, other, mask)` | wasm の `(a & c) \| (b & ~c)` と同順（要 differential 確認） |

- `v128.load` の実装（`core/simd/simd_memory.mbt`）は
  `load_u64_le(bytes, offset)` を 2 回呼ぶだけで、**offset の範囲検査をしない**。
  S3 で生成コードに OOB 検査を入れる（または既存メモリランタイムの検査済み経路を使う）。
- `v128_load` には `#borrow(bytes)` が付いており、`FixedArray[Byte]` の参照を借用する。

### 2.4 実験的 API の扱い（`moon check --deny-warn`）

`@simd` をそのまま使うと警告 `alert_experimental` が出て、`--deny-warn` ではエラーになる。
消費側の `moon.pkg` に次の 2 つを書くと **exit 0** になることを実測した。

```text
options(
  "allow-experimental-packages": [ "moonbitlang/core/simd" ],
)
warnings = "-alert_experimental"
```

- 実測: 上記なしでは `Error [0014] Warning (alert_experimental)` が呼び出しごとに出る。
- 実測: 上記ありで `moon check --deny-warn .` が `exit 0`（`Finished. moon: ran 3 tasks`）。
- `moon info` の `.mbti` には `core/simd` の関数が出ない（`pkg.generated.mbti` は空）。
  **公開インターフェースとして安定していない**ため、MoonBit の版を固定する必要がある。
- 追加の注意: モジュール名の末尾が `simd` のとき、`moonbitlang/core/simd` を無 alias で import すると
  blackbox test の暗黙 import と衝突する（実測: `Give moonbitlang/core/simd a different alias.`）。
  生成パッケージでは `@simd` alias を明示するか、モジュール名を避ける。

## 3. バックエンド別の可否（実測）

S0 プローブ（`V128` の const / add / xor / extract / struct field / FixedArray / load / store / Eq）:

再現（リポジトリルートで実行。出力は `docs/simd/evidence/moonbit_simd.txt` に保存される）:

```bash
export PATH="$HOME/.moon/bin:$PATH"
bash tools/simd_spec/probe_moonbit_simd.sh
```

このスクリプトは一時プローブパッケージ（`.local/build/simd-s0/mbt_probe`）を作り、
`@simd.i32x4_const` / `v128_xor` / `i32x4_extract_lane` を用いる 2 テスト（xor の lane0/lane3）を
native / wasm / wasm-gc / js の 4 ターゲットで実行し、**各ターゲットの exit 0 と `failed: 0` を個別に検査**する
（いずれかが失敗すればスクリプトは非ゼロ終了）。実行結果は `docs/simd/evidence/moonbit_simd.txt` にコミットされている。

```text
== moon test --target native ==   Total tests: 2, passed: 2, failed: 0.  exit=0
== moon test --target wasm ==     Total tests: 2, passed: 2, failed: 0.  exit=0
== moon test --target wasm-gc ==  Total tests: 2, passed: 2, failed: 0.  exit=0
== moon test --target js ==       Total tests: 2, passed: 2, failed: 0.  exit=0
PROBE: all targets passed
```

注: S0 実装時のローカル ad-hoc プローブ（V128 の const/add/xor/extract/ロード/ストア等を 1 プログラムで
実行したもの、native の `paddd` 逆アセンブル、C FFI の可否）は**コミットされた再現スクリプトを持たない**。
本ファイルで「実測」と書いた内容のうち、上記 2 テスト以外は S0 の一時記録であり、S1 以降で固定する。

| バックエンド | V128 / @simd | 生成物の観測 | 制約 |
|---|---|---|---|
| native (x86_64) | **可**（実行確認） | `i32x4_add` は `paddd %xmm1,%xmm0` の 1 命令。`v128_xor` は 2×64bit `xor`、load/store はバイト単位 helper 呼び出し | C FFI 可。全命令が 1 命令になるわけではない |
| wasm | **可**（実行確認） | `wasm2wat` で `(param v128)`、`v128.const i32x4 ...`、`i32x4.add`、`v128.store`、`v128.any_true` を確認 | 実行環境に SIMD が必要（Node は対応）。C FFI 不可 |
| wasm-gc | **可**（実行確認） | 実行結果は native と同一 | C FFI 不可。SIMD の lower は wasm と同一か要確認 |
| js | **可**（実行確認） | `V128` は BigInt。`V128::equal` は low/high 64bit を比較 | C FFI 不可。BigInt エミュレーションで性能は期待できない |

native の `addv` 逆アセンブル（実測）:

```text
0000000000018c70 <_M0FP25probe9simdprobe4addv>:
   18c70: 66 0f fe c1    paddd %xmm1,%xmm0
   18c74: 90             nop
   18c75: c3             ret
```

wasm 出力（`wasm2wat`、抜粋）:

```text
(type (;13;) (func (param v128 v128) (result v128)))
(func $_M0FP25probe9simdprobe4addv (type 13) (param ... v128) (param ... v128) (result v128)
  ...
  i32x4.add)
```

js 出力（抜粋）:

```js
function _M0IPC14v1284V128PB2Eq5equal(self, other) {
  return BigInt.asUintN(64, ... self) === BigInt.asUintN(64, ... other) && ...
}
```

## 4. C FFI の可否

- `extern "C" fn` + `options("native-stub": ["ffi.c"])` は native で動作した
  （`c_add64(1,2) == 3`）。
- **js / wasm バックエンドでは `extern "C"` 自体がコンパイルエラー**:

```text
$ moon check --target js .
Error [4156] ... extern "C" is unsupported in js backend.

$ moon check --target wasm .
Error [4156] ... extern "C" is unsupported in wasm backend.
```

- 既存リポジトリでも C FFI を使う `cmd/main` は `supported_targets = "native"` と
  `options("native-stub": ["ffi.c"])` を持つ。C FFI は native 専用という前提でよい。
- `#borrow` は `cmd/main` の `w2m_read_file` / `w2m_write_file` で
  `Bytes` / `FixedArray` 風の引数に使われている。ただし **`V128` を直接 C 関数へ渡す ABI は未検証**。
  native の性能追求で C intrinsics を使う場合は、`(UInt64, UInt64)` か
  `FixedArray[Byte]`（16B）経由に限定するのが安全。

## 5. 表現候補の比較

| 候補 | 表現 | 長所 | 短所 | 判定 |
|---|---|---|---|---|
| **A. 組み込み `V128` + `@simd`** | `V128` | 全 236 命令が表現可能。native は SSE2、wasm は Wasm SIMD に lower。実装量最小 | 実験的 API。ツールチェーン固定が必要。生成パッケージの moon.pkg に import/警告抑制が必要 | **S1 の第一候補** |
| B. `(UInt64, UInt64)` ペア | tuple / struct | 公開 API だけで完結。Hash/Compare/Eq を自前で定義可能。ポータブル | 236 命令を手実装。native/wasm のハードウェア SIMD は期待できない。コード量大 | A が使えない場合の fallback |
| C. `Bytes` / `FixedArray[Byte]` | 16 バイト | メモリとの相互変換が容易。ビット保持が明確 | 演算ごとに load/store。境界・別名・性能の制約大 | 値表現には非推奨（メモリ表現には有用） |
| D. C FFI 構造体 + intrinsic | native の C 構造体 | native で最高性能を狙える | native 専用。js/wasm 不可。ABI 検証が必要 | S7 の性能実験用 |
| E. ハイブリッド | A + 生成コード内 wrapper | 生成コードは wrapper だけを呼び、後で B に差し替え可能 | wrapper の設計・テストが必要 | **A と併用推奨** |

S1 の推奨:

- 値型は **A（組み込み `V128`）**。生成パッケージに `@simd` import と警告抑制を入れ、
  生成コードは `v128_const` / `v128_xor` / `v128_extract_i32` のような **ラッパー関数**を呼ぶ。
  ラッパーは生成ランタイム側に 1 箇所だけ置き、後で B に差し替えられるようにする。
- `v128.const` は `@simd.i32x4_const` で 16 バイトを 4×UInt32 として渡す（ビット保持）。
- `i32x4.extract_lane` は `@simd.i32x4_extract_lane` の `UInt32` を `Int32` にビット再解釈する。
- 生成パッケージの `moon.pkg` テンプレートに
  `import { "moonbitlang/core/simd" }`,
  `options("allow-experimental-packages": ["moonbitlang/core/simd"])`,
  `warnings = "-alert_experimental"` を追加する。
- MoonBit の最低版を `0.1.20261207` として記録し、CI の toolchain を固定する
  （この版より古い版での V128 の有無は未確認）。

## 6. 未確認・残る制約

1. この MoonBit 版より前の版に `V128` / `core/simd` があるかは未確認。
   CI の `setup-moonbit` は版を固定していないため、S1 で固定する。
2. `V128` の ABI（関数境界・配列・struct field）は MoonBit 内では動作確認したが、
   C FFI 境界では未検証。
3. `@simd` の各関数が native/wasm で **1 ハードウェア命令になるか**は命令ごとに異なる。
   S7 で命令別に確認する（S0 では `i32x4_add` と `v128_xor` の差だけ確認）。
4. js の BigInt 実装は値の等価性・ビット保持を確認したが、NaN の正規化や
   `f32x4.min/max` の NaN 挙動は未確認（S5 の differential で確認）。
5. `v128.load` / `store` は境界検査をしない。S3 で生成コード側の OOB 検査と
   trap 位置を設計する。
6. `core/simd` は `#internal(experimental)` のため、`moon info` の公開 API に出ない。
   `.mbti` に依存した互換性判定はできない。

## 7. 既知の MoonBit toolchain 問題（S5b で発見）

### 7.1 native `--release` の `@simd.i32x4_trunc_sat_*` 定数伝播

- 環境: `moon 0.1.20261207 (454d7df 2026-12-07)`、`moonc v1.0.0-rc2+ca74ebe6d (2026-12-04)`。
- 事象: 同じ関数内で **定数 `V128`** を `@simd.i32x4_trunc_sat_f64x2_s_zero` 等
  （`_s` 系一般。f32x4 でも発現）へ渡す呼び出しを複数含むと、native `--release` のみ
  条件に応じて一部の呼び出しが飽和せず `0x80000000`（`-2147483648`）を返すことがある
  （実測では f64x2 2 回連続の 2 回目、f32x4 混在時の 1 回目など）。debug native・js・wasm・wasm-gc は正しい。
  単一呼び出し・実行時値（引数/メモリ由来）は release でも正しいことを確認した。
  同じ定数の反復は個別に未確認（再現手順は下記のとおり最小化したもの）。
- 最小再現と実測: `.local/toolchain-issues/moonbit-native-release-trunc-sat.md`（git 管理外）と
  `docs/simd/constraints.md` 本節。再現コード（MoonBit、core/simd 使用）:
  ```moonbit
  fn main {
    let w6 = @simd.i32x4_const(0x00000000, 0x41e00000, 0xfff00000, 0x41efffff)
    let w7 = @simd.i32x4_const(0x00000000, 0x41f00000, 0x39a08cea, 0x46293e59)
    let r6 = @simd.i32x4_trunc_sat_f64x2_s_zero(w6)
    let r7 = @simd.i32x4_trunc_sat_f64x2_s_zero(w7)
    println(@simd.i32x4_extract_lane(r6, 0).reinterpret_as_int().to_string())
    println(@simd.i32x4_extract_lane(r7, 0).reinterpret_as_int().to_string())
  }
  ```
  → debug/js/wasm/wasm-gc は `2147483647` と `2147483647`、native release は `2147483647` と `-2147483648`。
  環境は `moon 0.1.20261207` / `moonc v1.0.0-rc2+ca74ebe6d`。
- 影響: wasm2moon の lower は 1 命令 = 1 実 API 呼び出しで仕様どおりだが、`v128.const` を直接
  `i32x4.trunc_sat_*` へ渡すモジュールを native `--release` で実行すると影響を受け得る。
- 回避: E58 の trunc_sat 2 ケースは入力に i32 引数 0 を `i32x4.splat` + `v128.xor` で混ぜて実行時値化した
  （意味論・期待値は不変）。生成コード自体は変更しない。
- 追跡: S6 の公式 SIMD テスト（`simd_i32x4_trunc_sat_f32x4.wast` / `simd_i32x4_trunc_sat_f64x2.wast`）を
  native release で実行する場合、同じ toolchain 問題に当たり得るため、S6 では target 別に切り分けて記録する。


### 7.2 JS target の core simd の signaling NaN 非適合（S6b で発見・回避）

- 事象 1（native/wasm/wasm-gc、両形状）: core simd の `f32x4/f64x2_min/max` と `ceil/floor/trunc/nearest` は
  signaling NaN を quiet 化せずビットをそのまま返す（Wasm 仕様は arithmetic NaN = quiet bit セットを要求）。
- 事象 2（JS target、プローブ実測）: core simd の **f32x4 系**の `pmin`/`pmax`/`neg`（および min/rounding 等）は
  JS target で signaling NaN を quiet 化して返す。**f64x2 系**の neg/pmin/pmax/min/max/rounding は JS でも
  sNaN ビットを保持する（native と同様）。Wasm 仕様は pmin/pmax でオペランド選択ビット保持、
  neg で符号ビットのみ反転を要求する。
- 回避（生成コード側で仕様どおりに実装。S6b。形状による差を避けるため両形状に適用）:
  - min/max と rounding は結果を quieting ヘルパで包む（NaN lane に quiet bit を OR）。
  - pmin/pmax は `f32x4/f64x2.lt/gt(b, a)` + `v128_bitselect(b, a, m)` のヘルパで実装。
  - neg は符号ビット XOR のヘルパで実装。
- 影響: 生成コードは全 4 target で仕様一致（プローブと E60 で確認）。core simd 自体の非適合は wasm2moon の範囲外として記録。

### 7.3 JS target のスカラー f32 NaN payload 境界（S6 の既知差分 1 件）

- 事象: spec `simd_splat.wast` L63 の `f32x4.splat` に `f32.const nan:0x1`（signaling NaN の payload）を
  渡す assert_return は、js target で 101/102（1 件不一致）になる。MoonBit の JS バックエンドでは
  Float が JS Number のため、エクスポート関数の f32 引数として sNaN payload を運べない。
  native/wasm/wasm-gc は 102/102。
- 位置付け: wasm2moon の lowering ではなく JS target のスカラー Float 境界の制約。S6 の native 適合は
  24,281/24,281（assert_trap 54/54、assert_invalid 669/669）。js は 24,280/24,281 で、この 1 件を既知差分として記録する。
