///|
/// tools/ssa_e2e: Structured SSA Phase 1/2a/3/4/6/7-memory-1 の e2e 差分テスト。
///
/// fixtures E01-E16 / E17-E31 / E32-E40 / E41-E47（docs/ssa/fixtures.md §7.2）の手書き Wasm を
///   decode → strict SSA で transpile → 生成パッケージ書き出し →
///   runner パッケージ生成 → `moon build --target native --release runner` →
///   実行 → 期待値比較
/// の順で検証する。期待値は Node engine オラクル（局部実装）でも独立に取得し、
/// runner 出力と完全一致することを確認する（fixtures §7.1.5）。
///
/// `--self-check` は「期待値を 1 ビット改ざんした比較が必ず不一致になること」と
/// 「runner 出力を改ざんするとオラクル比較が不一致になること」に加え、
/// Phase 4 で「統計期待値・op 名期待値の改ざん」も検出できることを検査し、
/// 比較器そのものの有効性を確認する（design §11.5）。
///
/// Phase 7-memory-1 の E46/E47 は基本 load/store の値・幅・符号・little-endian・
/// OOB trap・評価順を native 実行と engine オラクルで比較する。E47 の部分 store
/// 不変だけは runner 側で trap 後のメモリを観測できない（Runtime の trap は
/// `abort` でプロセス終了）ため、Node の trap 後メモリ読みと、生成された
/// `rt/memory.mbt` の checked store が境界検査→書き込みの順であることの
/// 静的検査を組み合わせる。
///
/// SIMD S3a の E48 は 16B 幅の `v128.load` / `v128.store` を同じ経路で検証する。
/// 16B の LE・lane 選択・offset・非アライン、最終有効位置（byte_len - 16）/
/// 1B 超過/巨大 offset の OOB trap、未使用 load/store の trap 保持、
/// addr→val の評価順、load/store の順序を engine オラクルと比較し、
/// OOB store の「1 バイトも書かない」は E47 と同じ Node の trap 後メモリ読みと
/// 生成コードの `check_v128` 検査順（16B 幅）の静的検査で確認する。
///
/// SIMD S3b の E49 は残り 20 命令（拡張 load 6・splat 4・zero 2・lane load/store 8）
/// を同じ経路で検証する。拡張 load はすべて 8B 読みで、符号拡張/ゼロ拡張の
/// lane 値、splat の全 lane 複製、zero の上位ゼロ、lane 命令の指定 lane のみ
/// 更新（他 lane・前後バイト不変）と lane 範囲境界、幅ごと（1/2/4/8B）の
/// 最終有効位置成功と 1B 超過 OOB、未使用 lane store の trap 保持、addr→vec の
/// 評価順、lane store→load の順序を engine オラクルと比較する。生成コードが
/// `check_bytes(..., width)` を正しい幅で経由すること、rt の `check_bytes` が
/// 幅込み境界式（`byte_len - width`）で書き込みを持たないことも静的に検査する。
///
/// SIMD S4a の E51 は v128 論理・bitselect・shuffle/swizzle の 7 命令を
/// data 無しの 1 関数で検証する。既知パターンに適用した結果を extract_lane で
/// 取り出し、lane ごとに重み 131^(lane+1) を掛けた順序依存の i64 チェックサム
/// にして engine オラクルと比較する。shuffle は 2 入力から lane 即値
/// 0/15/16/31 を選び、swizzle は index 0..15 と範囲外 index（API 実測どおり
/// 0 を返す）、bitselect は `(a&c)|(b&~c)` を 8 ビット境界パターンで固定する。
/// 生成コードが `@simd.v128_not` / `v128_and_` / `v128_andnot` / `v128_or_` /
/// `v128_bitselect(a, b, mask)` / `i8x16_shuffle(a, b, i0..i15)` /
/// `i8x16_swizzle(a, indices)` の形であることも静的に検査する。
///
/// SIMD S4b の E52 は i8x16 整数演算 17 命令（abs/neg/popcnt・shift 3・
/// 二項 11）を data 無しの 1 関数で検証する。abs/neg は -128 の wrap、
/// add/sub は wrap と飽和境界、min/max は signed/unsigned の食い違い、
/// avgr_u は `(a+b+1)>>1`、shift は count 0/1/7/8/9/15/255 の `count & 7`
/// マスクと符号/ゼロ拡張を同じ順序依存 i64 チェックサムで engine オラクルと
/// 比較する。生成コードが実 API 名（`@simd.i8x16_abs` / `i8x16_add_sat_s` /
/// `i8x16_shl(v, s)` など）と正しい引数個数で、shift に呼び出し側の `& 7` を
/// 付けないことも静的に検査する（mod 8 は MoonBit simd ライブラリ側の契約）。
///
/// SIMD S4c の E53 は整数比較 36 命令（i8x16/i16x8/i32x4 の 10 演算ずつと
/// i64x2 の符号付き 6 演算）を data 無しの 1 関数で検証する。結果は V128 の
/// マスク（真なら lane 全ビット 1、偽なら 0）で、形状ごとの境界
/// （0x00/0x01、0x7F/0x80、0xFF/0x00、0x7FFF/0x8000、0xFFFF/0x0000、
/// 0x7FFFFFFF/0x80000000、0xFFFFFFFF/0、0x7FFF.../0x8000...、-1/0）を
/// s/u の大小差と等値の両方で固定する。全演算・全 lane を通した通し番号の
/// 重み 131^(位置+1)（mod 2^64）の i64 チェックサムで engine オラクルと
/// 比較する。生成コードが `@simd.i8x16_eq(a, b)` 等の実 API 名・2 引数で、
/// 結果を `.reinterpret_as_int()` 等で int 化しないことも静的に検査する。
///
/// SIMD S4d の E54 は i16x8 整数演算 18 命令（abs/neg/q15mulr_sat_s・shift 3・
/// add と飽和 2・sub と飽和 2・mul・min/max の s/u・avgr_u）を data 無しの
/// 1 関数で検証する。abs(-32768)→-32768、neg(-32768)→-32768 の wrap、
/// add/sub の wrap、add_sat_s/u・sub_sat_s/u の飽和境界（32767+1、
/// -32768-1、65535+1、0-65535）、mul の i16 下位 wrap（0x8000*2、
/// 0x7FFF*0x7FFF）、min/max の signed/unsigned 差、avgr_u（65535+65535、
/// 1+2、0+0）、q15mulr_sat_s の丸めと +32767 飽和、shift count 0/1/8/15/
/// 16/17/255 の `count & 15` マスクと符号/ゼロ拡張を、演算番号と lane の
/// 通し番号を重みに使う i64 チェックサムで engine オラクルと比較する。
/// 生成コードが実 API 名（`@simd.i16x8_abs` / `i16x8_add_sat_s` /
/// `i16x8_q15mulr_sat_s` / `i16x8_shl(v, s)` など）と正しい引数個数で、
/// shift に呼び出し側の `& 15` を付けないことも静的に検査する（mod 16 は
/// MoonBit simd ライブラリ側の契約）。
///
/// SIMD S4e の E55 は i32x4 整数演算 12 命令（abs/neg・shift 3・add/sub/mul・
/// min/max の s/u）と i64x2 整数演算 8 命令（abs/neg・shift 3・add/sub/mul）を
/// data 無しの 1 関数で検証する。i32x4 は abs/neg(0x80000000) の wrap、
/// add/sub/mul の 32-bit wrap（0x80000000*2、0xFFFFFFFF*0xFFFFFFFF、0x7FFFFFFF^2）、
/// min/max の s/u 境界（0x7FFFFFFF/0x80000000、0xFFFFFFFF/0）、shift count
/// 0/1/16/31/32/33/255 の `count & 31` マスクと符号/ゼロ拡張、i64x2 は
/// abs/neg(0x8000000000000000) の wrap、add/sub/mul の 64-bit wrap
/// （0x8000...*2、(-1)*(-1)）、shift count 0/1/32/63/64/65/255 の `count & 63`
/// マスクと符号/ゼロ拡張を、演算番号と lane の通し番号を重みに使う i64
/// チェックサムで engine オラクルと比較する。生成コードが実 API 名
/// （`@simd.i32x4_abs` / `i32x4_min_s` / `i32x4_shl(v, s)` / `i64x2_mul` /
/// `i64x2_shl(v, s)` など）と正しい引数個数で、shift に呼び出し側の
/// `& 31` / `& 63` を付けないことも静的に検査する（mod 32 / mod 64 は MoonBit
/// simd ライブラリ側の契約）。
///
/// SIMD S4f の E56 は narrow 4（i8x16/i16x8 の s/u 飽和）・extend 12
/// （i16x8/i32x4/i64x2 の low/high × s/u）・extmul 12（同じ 3 形状の
/// low/high × s/u）・extadd_pairwise 4（i8x16→i16x8 と i16x8→i32x4 の s/u）・
/// dot 1（i32x4.dot_i16x8_s）を data 不要の 11 ケースで検証する。narrow は
/// 127/128/-128/-129・255・-1・65535→0（u）の飽和境界と 2 入力の連結順、
/// extend は負値の符号拡張とゼロ拡張、extmul は -128*-128=16384・255*255=65025・
/// -32768*-32768・0xFFFFFFFF*0xFFFFFFFF などの境界、extadd_pairwise は隣接ペア和
/// （負値・255+255・-32768+-32768）、dot は -32768*-32768*2 の 2^31 wrap と
/// 負値のペア積和を、演算番号と lane の通し番号を重みに使う i64 チェックサムで
/// engine オラクルと比較する。生成コードが実 API 名（`@simd.i8x16_narrow_i16x8_s` /
/// `i16x8_extend_low_i8x16_s` / `i64x2_extmul_high_i32x4_u` /
/// `i32x4_extadd_pairwise_i16x8_u` / `i32x4_dot_i16x8_s` など）と正しい引数個数
/// （1 入力/2 入力）で、呼び出し回数どおりかつ V128 のまま現れることも静的に
/// 検査する。
///
/// SIMD S5a の E57 は f32x4 / f64x2 の浮動小数点 36 命令（splat 2・lane 4・
/// 丸め 8・演算 22）を data 不要の 8 ケースで検証する。splat は -0.0・最小
/// subnormal・±inf・NaN を含む値で全 lane 一致、lane は全 lane の extract と
/// replace 後の全 lane チェックサムで他 lane 不変を確認する。arith は通常値・
/// ±0・±inf・subnormal・NaN・0 除算・overflow/underflow で add/sub/mul/div、
/// abs/neg の符号（-0→+0、+0→-0、-0→+0）、sqrt（0, -0, 4, 2, -1, ±inf,
/// subnormal）を比較する。min/max/pmin/pmax は NaN の引数順依存
/// （pmin(NaN,1) と pmin(1,NaN)、pmax も同様）と ±0 の規則差を固定し、丸めは
/// ceil/floor/trunc/nearest の 0.5 ties（nearest の ties-to-even）、負値、
/// ±0、整数境界、±inf、NaN を確認する。
/// NaN lane は payload が engine 間で異なるため生ビット一致を要求せず、抽出した
/// scalar の `f32.ne(x,x)` / `f64.ne(x,x)` で NaN 性を検査し、NaN は既知の
/// canonical NaN（f32 0x7FC00000 / f64 0x7FF8000000000000）、非 NaN は生ビットへ
/// 正規化してから全 lane を重み付き i64 チェックサムへ畳み込む（SIMD の float
/// 比較は S5c のため、抽出後の scalar 比較を使う）。生成コードは実 API 名・
/// 引数個数・呼び出し回数に加え、extract_lane の lane 分布と replace_lane の
/// `(v, x, lane)` 引数順（第 3 引数が lane 即値、第 2 引数が f32/f64 式）を
/// 静的に検査する。
///
/// SIMD S5b の E58 は、浮動小数点比較 12 命令と変換 10 命令（demote/promote 2・
/// convert 4・trunc_sat 4）を data 不要の 8 ケースで検証する。比較は NaN（eq/lt/
/// gt/le/ge が偽・ne のみ真）・±0 の等値・大小・subnormal を i32x4 lane のマスク
/// （0xFFFFFFFF/0、i64.extend_i32_u で全 32 bit 比較）で、demote/promote は通常値・
/// subnormal・±0・±inf・NaN（NaN 性で比較）と demote の上位 2 lane = 0 / promote の
/// 下位 2 lane 拡張を、convert は INT_MIN/INT_MAX・-1・0・1・0x7FFFFFFF・
/// 2^24/2^31/2^32 境界の ties-to-even と f64x2 の下位 2 lane のみ変換を、trunc_sat は
/// NaN→0・±inf/範囲外有限値の飽和・負値の `_u`→0・小数切り捨て・f64x2 の上位 2 lane
/// = 0 を、それぞれ重み付き i64 チェックサムで engine オラクルと比較する。trunc_sat の
/// 2 ケースは、MoonBit native --release の `@simd.i32x4_trunc_sat_*` 定数伝播バグ
/// （既知の toolchain 制約、docs/simd/constraints.md 参照）を避けるため、i32 引数 0 を
/// i32x4.splat + v128.xor で混ぜた実行時入力を用いる（テスト内容は定数入力と同一で、
/// unwasm の lowering 意味論は不変）。生成コードは実 API 名・引数個数・呼び出し
/// 回数に加え、比較/変換結果を V128 のまま int 化しないことも静的に検査する。
///
/// SIMD S6b の E60 は、f32x4 / f64x2 の min/max と ceil/floor/trunc/nearest
/// （6 命令 × 2 形状 = 12 演算）が signaling NaN 入力に対して quiet bit の立った
/// arithmetic NaN を返すことを、data 不要・trap なしの 4 ケースで検証する。
/// 結果は整数 lane（`i32x4.extract_lane` / `i64x2.extract_lane`）として取り出し、
/// NaN lane は quiet bit の有無で canonical quiet NaN / signaling sentinel へ
/// 正規化してチェックサムへ畳む（payload の target 差を許容しつつ NaN 性と
/// quiet bit をビット検証し、非 NaN lane は ±0・inf・subnormal・通常値を生ビットで
/// 比較する）。`E60-quiet-f32x4` / `E60-quiet-f64x2` は min/max と 4 rounding に
/// 加え、qNaN のみの入力へ rounding を適用した exact fold で qNaN payload の
/// 不変も確認する。`E60-pminpmax-f32x4` / `E60-pminpmax-f64x2` は pmin/pmax が
/// オペランド選択（sNaN 第 1 オペランドを quiet 化せずそのまま返す）であることを
/// 生ビット exact fold で固定する。生成コードは、対象 12 演算が
/// `_w2m_quiet_f32x4(...)` / `_w2m_quiet_f64x2(...)` の 1 let 内ラップで包まれ、
/// pmin/pmax は quieting で包まず比較 + bitselect の `_w2m_pmin_*` /
/// `_w2m_pmax_*` ヘルパ呼び出しへ lower され（`@simd.f32x4_pmin` 等は生成されない）、
/// ヘルパ定義が chunk 先頭に shape ごとに quiet → neg → pmin → pmax の順で必要なものだけ
/// 1 個ずつ生成されること、ヘルパ不要の既存 E57 ケースにヘルパが付かないことを
/// 静的に検査する。
///
/// Phase 7-indirect の E62 は funcref table 経由の `call_indirect (type $t)` を
/// 9 ケースで検証する。正常系は i32/i64/f32/f64 の 4 シグネチャを table 0 から
/// 呼び分ける `E62-indirect-scalar-types`、table 0（scalar）と table 1（v128
/// シグネチャ 2 関数）を使い分けて v128 引数・戻り値を運ぶ `E62-indirect-v128`、
/// 2 引数 callee の引数評価順と index 最上位を固定する `E62-indirect-arg-order`、
/// 自己再帰 fact と相互再帰 even/odd を同一 table の index 0/1/2 で行う
/// `E62-indirect-recursion`、callee が mutable global と memory を更新する
/// `E62-indirect-callee-global-mem`。trap 系は範囲外 index（2 と -1）、未初期化
/// 要素、シグネチャ不一致を Node engine オラクルと比較する（Node/V8 は未初期化
/// 要素を "function signature mismatch" に正規化するため、runner の
/// `wasm trap: uninitialized table element` も `trap:indirect_call_type_mismatch`
/// として比較し、区別は生成コードの abort 文言で静的に固定する）。生成コードは
/// 明示 bounds check（`index.reinterpret_as_uint() >= rt.tables[T].length()...` →
/// `wasm trap: out of bounds table access`）→ `rt.table_get` → 未初期化・型不一致の
/// abort → `rt.func_packed` → `(rt.fn_sig_<sig_id>[_ci_p & 0xFFFFF])(rt, args...)`
/// の順に現れ、table/sig 別の呼び出し回数・guard 順序・引数順を静的に検査する。
///
/// SIMD S7b の E63 は v128 メモリのデータ配列束縛（`_w2m_mem_data`）と
/// memory.grow 後の再読込を検証する。当初は memory.grow を Legacy フォールバック
/// する callee 側に置いていたが、Phase 7-bulk で SSA 適格になったため grow callee
/// を含む 3 ケースは strict SSA（2 関数）へ更新した。
/// E63-callfree-loop-v128 は call を含まない v128.load/v128.store ループで、
/// immutable な `let _w2m_mem_data = rt.mem.data`（再読込なし）の生成コード契約と
/// チェックサムを engine オラクルで比較する。E63-grow-call-v128 /
/// E63-grow-callee-v128 / E63-indirect-grow-v128 は callee が memory.grow した後に
/// caller が v128.store/v128.load で新メモリを読み書きし、call/call_indirect 直後の
/// `_w2m_mem_data = rt.mem.data` 再読込を値で検証する（旧 data を掴んだままだと
/// 旧ページの値が見えて不一致になる）。生成コードは immutable/mutable 束縛の行数、
/// call 直後の再読込位置、v128 メモリ式が `_w2m_mem_data` を参照することを静的に
/// 検査する。
///
/// 決定論的: 乱数・時刻・並列実行を使わない。作業ディレクトリは `--work-root`
/// （既定 `.local/ssa_e2e`、環境変数 `W2M_SSA_E2E_WORK`）配下でケースごとに
/// 再作成する。

///|
struct E2eOptions {
  work_root : String
  oracle : String
  self_check : Bool
  show_help : Bool
  moon_bin : String
}

///|
fn e2e_print_usage() -> Unit {
  println(
    "Usage: moon run --target native tools/ssa_e2e -- [options]\n" +
    "Options:\n" +
    "  --oracle <engine>    Reference oracle (Phase 2a: engine only)\n" +
    "  --self-check         Verify that tampered expectations are detected\n" +
    "  --work-root <dir>    Work directory (default: .local/ssa_e2e or W2M_SSA_E2E_WORK)\n" +
    "  -h, --help           Show this help\n" +
    "exit code: 0 = all cases pass, 1 = failure, 2 = usage error",
  )
}

///|
fn e2e_parse_options(args : Array[String]) -> Result[E2eOptions, String] {
  let mut work_root_opt : String? = None
  let mut oracle = "engine"
  let mut self_check = false
  let mut show_help = false
  let mut i = 1
  while i < args.length() {
    let a = args[i]
    if a == "-h" || a == "--help" {
      show_help = true
    } else if a == "--oracle" {
      if i + 1 >= args.length() {
        return Err("--oracle requires a value")
      }
      i += 1
      oracle = args[i]
    } else if a == "--work-root" {
      if i + 1 >= args.length() {
        return Err("--work-root requires a value")
      }
      i += 1
      work_root_opt = Some(args[i])
    } else if a == "--self-check" {
      self_check = true
    } else if a.has_prefix("-") {
      return Err("unknown option: \{a}")
    } else {
      return Err("unexpected argument: \{a}")
    }
    i += 1
  }
  if oracle != "engine" {
    return Err(
      "unsupported oracle '\{oracle}' (Phase 2a supports only 'engine'; wasm5 is not wired yet)",
    )
  }
  let raw_root = match work_root_opt {
    Some(p) => p
    None => @sys.get_env_or("W2M_SSA_E2E_WORK", ".local/ssa_e2e")
  }
  let moon_candidate = @common.path_join(@sys.moon_home(), "bin/moon")
  let moon_bin = if @sys.is_file(moon_candidate) {
    moon_candidate
  } else {
    "moon"
  }
  Ok({
    work_root: @sys.abs_path(raw_root),
    oracle,
    self_check,
    show_help,
    moon_bin,
  })
}

///|
struct CaseOutcome {
  id : String
  fixture : String
  title : String
  mut passed : Bool
  mut cells : Int32
  mut cells_passed : Int32
  failures : Array[String]
  mut actual : OracleResult?
  mut oracle : OracleResult?
  mut reject_message : String?
  /// strict SSA 変換の統計（self-check の統計期待値改ざん検出用）。
  mut stats : @w2m.TranspileStats?
}

///|
fn CaseOutcome::check(self : CaseOutcome, ok : Bool, what : String) -> Unit {
  self.cells = self.cells + 1
  if ok {
    self.cells_passed = self.cells_passed + 1
  } else {
    self.passed = false
    self.failures.push(what)
  }
}

///|
/// SSA 生成関数数がケースの期待値と一致するか。self-check の統計改ざん検出にも使う。
fn e2e_stats_match(stats : @w2m.TranspileStats, c : E2eCase) -> Bool {
  stats.ssa_functions == c.expected_ssa_functions
}

///|
/// E67-atomic-rmw が実行する 42 命令の wasm mnemonic 一覧。
fn e2e_e67_rmw_expected_ops() -> Array[String] {
  let out : Array[String] = []
  for op_name in ["add", "sub", "and", "or", "xor", "xchg"] {
    out.push("i32.atomic.rmw." + op_name)
    out.push("i64.atomic.rmw." + op_name)
    out.push("i32.atomic.rmw8." + op_name + "_u")
    out.push("i32.atomic.rmw16." + op_name + "_u")
    out.push("i64.atomic.rmw8." + op_name + "_u")
    out.push("i64.atomic.rmw16." + op_name + "_u")
    out.push("i64.atomic.rmw32." + op_name + "_u")
  }
  out
}

///|
/// Phase 4 の各ケースで `ssa_op_counts` に載るべき op 名（plan §4:
/// 統計に新 op 名が載ることを assert する）。空配列は「特に断言しない」。
fn e2e_expected_ops(id : String) -> Array[String] {
  match id {
    "E04" | "E05" | "E32" => ["i64.const"]
    "E10" => ["i32.rem_s"]
    "E33" => ["i64.add", "i64.mul"]
    "E34" => ["i32.div_s", "i32.rem_s", "i32.add"]
    "E35" => ["i64.div_s", "i64.rem_s", "i64.div_u", "i64.rem_u"]
    "E36" => ["i32.shl", "i64.shl", "i64.extend_i32_u"]
    "E37" => ["i32.clz", "i32.ctz", "i32.popcnt"]
    "E38" =>
      [
        "i64.extend_i32_s", "i64.extend_i32_u", "i32.extend8s", "i32.extend16s",
        "i64.extend8s", "i64.extend16s", "i64.extend32s", "i32.wrap_i64",
      ]
    "E39" =>
      ["i32.lt_s", "i32.lt_u", "i32.gt_s", "i32.gt_u", "i32.le_s", "i32.ge_s"]
    "E40" => ["i64.rotl", "i64.rotr"]
    "E42" =>
      ["v128.const", "v128.xor", "local.set", "local.get", "i32x4.extract_lane"]
    // E43: 整数 lane 23 命令のすべてが統計に載ることを固定する。
    "E43" =>
      [
        "i8x16.extract_lane_s", "i8x16.extract_lane_u", "i16x8.extract_lane_s", "i16x8.extract_lane_u",
        "i32x4.extract_lane", "i64x2.extract_lane", "i8x16.replace_lane", "i16x8.replace_lane",
        "i32x4.replace_lane", "i64x2.replace_lane", "i8x16.splat", "i16x8.splat",
        "i32x4.splat", "i64x2.splat", "i8x16.bitmask", "i16x8.bitmask", "i32x4.bitmask",
        "i64x2.bitmask", "i8x16.all_true", "i16x8.all_true", "i32x4.all_true", "i64x2.all_true",
        "v128.any_true",
      ]
    // E50: v128 の block/if/loop 運搬。構文・分岐・lane 抽出が統計に載る。
    "E50" =>
      [
        "v128.const", "v128.xor", "i32x4.bitmask", "i32x4.extract_lane", "if", "loop",
        "br_if",
      ]
    // E44: f32/f64 の二項 14・単項 14・比較 12・定数 2 が統計に載る。
    "E44" =>
      [
        "f32.add", "f32.sub", "f32.mul", "f32.div", "f32.min", "f32.max", "f32.copysign",
        "f32.abs", "f32.neg", "f32.ceil", "f32.floor", "f32.trunc", "f32.nearest",
        "f32.sqrt", "f64.add", "f64.sub", "f64.mul", "f64.div", "f64.min", "f64.max",
        "f64.copysign", "f64.abs", "f64.neg", "f64.ceil", "f64.floor", "f64.trunc",
        "f64.nearest", "f64.sqrt", "f32.eq", "f32.ne", "f32.lt", "f32.gt", "f32.le",
        "f32.ge", "f64.eq", "f64.ne", "f64.lt", "f64.gt", "f64.le", "f64.ge", "f32.const",
        "f64.const",
      ]
    "E44-nan-cmp" =>
      [
        "f32.eq", "f32.ne", "f32.lt", "f32.gt", "f32.le", "f32.ge", "f64.eq", "f64.ne",
        "f64.lt", "f64.gt", "f64.le", "f64.ge",
      ]
    "E44-nan-f32" => ["f32.const", "f32.min"]
    "E44-nan-f64" => ["f64.const", "f64.min"]
    // E45: 変換 22 命令のすべて。
    "E45" =>
      [
        "f32.convert_i32_s", "f32.convert_i32_u", "f32.convert_i64_s", "f32.convert_i64_u",
        "f64.convert_i32_s", "f64.convert_i32_u", "f64.convert_i64_s", "f64.convert_i64_u",
        "i32.trunc_f32_s", "i32.trunc_f32_u", "i32.trunc_f64_s", "i32.trunc_f64_u",
        "i64.trunc_f32_s", "i64.trunc_f32_u", "i64.trunc_f64_s", "i64.trunc_f64_u",
        "f32.demote_f64", "f64.promote_f32", "i32.reinterpret_f32", "i64.reinterpret_f64",
        "f32.reinterpret_i32", "f64.reinterpret_i64",
      ]
    "E45-nan-trap" | "E45-range-trap" => []
    // P2-3: trunc の成功境界と s/u × i32/i64 の trap 境界。各ケースの
    // trunc 命令と（成功側は）畳み込み命令が統計に載ることを固定する。
    "E45-trunc-bounds" =>
      [
        "i32.trunc_f32_s", "i32.trunc_f32_u", "i64.extend_i32_s", "i64.extend_i32_u",
        "i64.add",
      ]
    "E45-trap-i32s-low" => ["f32.const", "i32.trunc_f32_s"]
    "E45-trap-i32u-neg" | "E45-trap-i32u-high" =>
      ["f32.const", "i32.trunc_f32_u"]
    "E45-trap-i32s-f64-nan" | "E45-trap-i32s-f64-high" =>
      ["f64.const", "i32.trunc_f64_s"]
    "E45-trap-i64s-f32-nan" | "E45-trap-i64s-f32-high" =>
      ["f32.const", "i64.trunc_f32_s"]
    "E45-trap-i64u-f64-neg" | "E45-trap-i64u-f64-high" =>
      ["f64.const", "i64.trunc_f64_u"]
    // E46: load 14 命令のすべてが統計に載る。
    "E46" =>
      [
        "i32.load", "i64.load", "f32.load", "f64.load", "i32.load8_s", "i32.load8_u",
        "i32.load16_s", "i32.load16_u", "i64.load8_s", "i64.load8_u", "i64.load16_s",
        "i64.load16_u", "i64.load32_s", "i64.load32_u",
      ]
    // E46-store: store 9 命令のすべてが統計に載る（読み戻しの load も確認）。
    "E46-store" =>
      [
        "i32.store", "i64.store", "f32.store", "f64.store", "i32.store8", "i32.store16",
        "i64.store8", "i64.store16", "i64.store32", "i32.load", "i64.load", "i32.load8_u",
        "i64.load32_u", "f32.load", "f64.load",
      ]
    // E47: 各ケースで実行されるメモリ op と、評価順/境界の関連命令。
    "E47-last-valid" | "E47-oob-one-byte" => ["i32.load"]
    "E47-last-valid-i64" | "E47-oob-width8" => ["i64.load"]
    "E47-oob-width2" => ["i32.load16_u"]
    "E47-oob-offset" | "E47-oob-huge-offset" | "E47-oob-zero-page" =>
      ["i32.load"]
    "E47-partial-store-unchanged" => ["i32.store8", "i32.store"]
    "E47-store-order" => ["i32.store", "i32.load"]
    "E47-load-store-order" => ["i32.store", "i32.load"]
    "E47-order-addr-before-val" => ["i32.div_s", "i32.load", "i32.store"]
    "E47-order-value-before-bounds" => ["i32.div_s", "i32.store"]
    "E47-oob-load-unused" => ["i32.load", "drop"]
    "E47-oob-store-unused" => ["i32.store"]
    "E47-mem-in-if" | "E47-mem-in-if-else" =>
      ["i32.store", "i32.load", "local.get"]
    "E47-mem-in-loop" => ["i32.store", "i32.load", "local.tee", "br_if"]
    // E48: SIMD S3a の 16B load/store。各ケースで実行される命令を固定する。
    "E48-load" => ["v128.load", "i32x4.extract_lane", "i64.extend_i32_u"]
    "E48-store" | "E48-store-offset" =>
      [
        "v128.store", "v128.load", "v128.const", "i32x4.extract_lane", "i32.load",
      ]
    "E48-last-valid" => ["v128.load", "i32x4.extract_lane"]
    "E48-oob-one-byte" => ["v128.load", "i32x4.extract_lane"]
    "E48-oob-store" => ["v128.store", "v128.const"]
    "E48-oob-offset-huge" => ["v128.load", "i32x4.extract_lane"]
    "E48-oob-load-unused" => ["v128.load", "drop"]
    "E48-oob-store-unused" => ["v128.store", "v128.const"]
    "E48-order-addr-before-val" => ["i32.div_s", "v128.load", "v128.store"]
    "E48-load-store-order" => ["v128.load", "v128.store", "i32x4.extract_lane"]
    "E48-partial-store-unchanged" => ["v128.store", "v128.const"]
    // E49: SIMD S3b の 20 命令。各ケースで実行される命令を固定する。
    "E49-extend" =>
      [
        "v128.load8x8_s", "v128.load8x8_u", "v128.load16x4_s", "v128.load16x4_u",
        "v128.load32x2_s", "v128.load32x2_u", "i16x8.extract_lane_u", "i32x4.extract_lane",
        "i64x2.extract_lane", "i64.extend_i32_u",
      ]
    "E49-splat" =>
      [
        "v128.load8_splat", "v128.load16_splat", "v128.load32_splat", "v128.load64_splat",
        "i8x16.extract_lane_u", "i16x8.extract_lane_u", "i32x4.extract_lane", "i64x2.extract_lane",
      ]
    "E49-zero" =>
      [
        "v128.load32_zero", "v128.load64_zero", "i32x4.extract_lane", "i64x2.extract_lane",
      ]
    "E49-lane-load" =>
      [
        "v128.load8_lane", "v128.load16_lane", "v128.load32_lane", "v128.load64_lane",
        "v128.const", "i8x16.extract_lane_u", "i16x8.extract_lane_u", "i32x4.extract_lane",
        "i64x2.extract_lane",
      ]
    "E49-lane-store" =>
      [
        "v128.store8_lane", "v128.store16_lane", "v128.store32_lane", "v128.store64_lane",
        "v128.load", "v128.const", "i32x4.extract_lane",
      ]
    "E49-last-valid-1" =>
      ["v128.load8_splat", "i8x16.extract_lane_u", "i64.extend_i32_u"]
    "E49-oob-1" => ["v128.load8_splat", "i32x4.extract_lane"]
    "E49-last-valid-2" => ["v128.load16_splat", "i16x8.extract_lane_u"]
    "E49-oob-2" => ["v128.load16_splat", "i32x4.extract_lane"]
    "E49-last-valid-4" =>
      ["v128.load32_zero", "v128.load32_splat", "i32x4.extract_lane"]
    "E49-oob-4-zero" => ["v128.load32_zero", "i32x4.extract_lane"]
    "E49-oob-4-splat" => ["v128.load32_splat", "i32x4.extract_lane"]
    "E49-last-valid-8" =>
      [
        "v128.load8x8_s", "v128.load8x8_u", "v128.load16x4_s", "v128.load16x4_u",
        "v128.load32x2_s", "v128.load32x2_u", "v128.load64_splat", "v128.load64_zero",
        "i16x8.extract_lane_u", "i32x4.extract_lane", "i64x2.extract_lane",
      ]
    "E49-oob-8-extend" => ["v128.load8x8_s", "i32x4.extract_lane"]
    "E49-oob-8-splat" => ["v128.load64_splat", "i32x4.extract_lane"]
    "E49-oob-8-zero" => ["v128.load64_zero", "i32x4.extract_lane"]
    "E49-last-valid-lane" =>
      [
        "v128.load8_lane", "v128.load16_lane", "v128.load32_lane", "v128.load64_lane",
        "v128.store8_lane", "v128.store16_lane", "v128.store32_lane", "v128.store64_lane",
        "v128.load", "v128.const", "i32x4.extract_lane", "i8x16.extract_lane_u",
        "i16x8.extract_lane_u", "i64x2.extract_lane",
      ]
    "E49-oob-lane-load-8" =>
      ["v128.load8_lane", "v128.const", "i32x4.extract_lane"]
    "E49-oob-lane-load-16" =>
      ["v128.load16_lane", "v128.const", "i32x4.extract_lane"]
    "E49-oob-lane-load-32" =>
      ["v128.load32_lane", "v128.const", "i32x4.extract_lane"]
    "E49-oob-lane-load-64" =>
      ["v128.load64_lane", "v128.const", "i32x4.extract_lane"]
    "E49-oob-lane-store-8" => ["v128.store8_lane", "v128.const"]
    "E49-oob-lane-store-16" => ["v128.store16_lane", "v128.const"]
    "E49-oob-lane-store-32" => ["v128.store32_lane", "v128.const"]
    "E49-oob-lane-store-64" => ["v128.store64_lane", "v128.const"]
    "E49-oob-lane-store-unused" => ["v128.store8_lane", "v128.const"]
    "E49-oob-extend-unused" => ["v128.load8x8_s", "drop"]
    "E49-oob-offset-huge" => ["v128.load16x4_u", "i32x4.extract_lane"]
    "E49-order-addr-before-vec" =>
      ["i32.div_s", "v128.load8x8_s", "v128.store8_lane"]
    "E49-order-lane-load-addr-before-vec" =>
      ["i32.div_s", "v128.load8_splat", "v128.load8_lane", "i32x4.extract_lane"]
    "E49-lane-store-order" =>
      [
        "v128.store8_lane", "v128.store32_lane", "v128.store64_lane", "i32.load",
        "v128.load", "v128.const", "i32x4.extract_lane", "i64.extend_i32_u",
      ]
    "E49-partial-lane-store-unchanged" => ["v128.store64_lane", "v128.const"]
    // E51: SIMD S4a の 7 命令（論理・bitselect・shuffle/swizzle）。各ケースで
    // 実行される命令とチェックサム畳み込み（local/extract/extend/mul/add）を
    // 固定する。
    "E51-logic" =>
      [
        "v128.not", "v128.and", "v128.andnot", "v128.or", "v128.const", "i32x4.extract_lane",
        "local.set", "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E51-bitselect" =>
      [
        "v128.bitselect", "v128.const", "i32x4.extract_lane", "local.set", "local.get",
        "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E51-shuffle" =>
      [
        "i8x16.shuffle", "v128.const", "i8x16.extract_lane_u", "local.set", "local.get",
        "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E51-swizzle" =>
      [
        "i8x16.swizzle", "v128.const", "i8x16.extract_lane_u", "local.set", "local.get",
        "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    // E52: SIMD S4b の 17 命令。各ケースで実行される命令とチェックサム畳み込みを
    // 固定する。
    "E52-unary" =>
      [
        "i8x16.abs", "i8x16.neg", "i8x16.popcnt", "v128.const", "i8x16.extract_lane_u",
        "local.set", "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E52-addsub" =>
      [
        "i8x16.add", "i8x16.sub", "i8x16.add_sat_s", "i8x16.add_sat_u", "i8x16.sub_sat_s",
        "i8x16.sub_sat_u", "v128.const", "i8x16.extract_lane_u", "local.set", "local.get",
        "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E52-minmax-avgr" =>
      [
        "i8x16.min_s", "i8x16.min_u", "i8x16.max_s", "i8x16.max_u", "i8x16.avgr_u",
        "v128.const", "i8x16.extract_lane_u", "local.set", "local.get", "i64.extend_i32_s",
        "i64.const", "i64.mul", "i64.add",
      ]
    "E52-shift-shl" =>
      [
        "i8x16.shl", "v128.const", "i32.const", "i8x16.extract_lane_u", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E52-shift-shr-s" =>
      [
        "i8x16.shr_s", "v128.const", "i32.const", "i8x16.extract_lane_u", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E52-shift-shr-u" =>
      [
        "i8x16.shr_u", "v128.const", "i32.const", "i8x16.extract_lane_u", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    // E53: SIMD S4c の整数比較 36 命令。各形状の全比較とチェックサム畳み込みを
    // 固定する（i64x2 は符号付き 6 命令のみ）。
    "E53-i8x16" =>
      [
        "i8x16.eq", "i8x16.ne", "i8x16.lt_s", "i8x16.lt_u", "i8x16.gt_s", "i8x16.gt_u",
        "i8x16.le_s", "i8x16.le_u", "i8x16.ge_s", "i8x16.ge_u", "v128.const", "i8x16.extract_lane_u",
        "local.set", "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E53-i16x8" =>
      [
        "i16x8.eq", "i16x8.ne", "i16x8.lt_s", "i16x8.lt_u", "i16x8.gt_s", "i16x8.gt_u",
        "i16x8.le_s", "i16x8.le_u", "i16x8.ge_s", "i16x8.ge_u", "v128.const", "i16x8.extract_lane_u",
        "local.set", "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E53-i32x4" =>
      [
        "i32x4.eq", "i32x4.ne", "i32x4.lt_s", "i32x4.lt_u", "i32x4.gt_s", "i32x4.gt_u",
        "i32x4.le_s", "i32x4.le_u", "i32x4.ge_s", "i32x4.ge_u", "v128.const", "i32x4.extract_lane",
        "local.set", "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E53-i64x2" =>
      [
        "i64x2.eq", "i64x2.ne", "i64x2.lt_s", "i64x2.gt_s", "i64x2.le_s", "i64x2.ge_s",
        "v128.const", "i64x2.extract_lane", "local.set", "local.get", "i64.const",
        "i64.mul", "i64.add",
      ]
    // E54: SIMD S4d の i16x8 18 命令。各ケースで実行される命令と
    // チェックサム畳み込み（i16x8.extract_lane_u / i64.extend_i32_s）を固定する。
    "E54-unary" =>
      [
        "i16x8.abs", "i16x8.neg", "v128.const", "i16x8.extract_lane_u", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E54-addsub" =>
      [
        "i16x8.add", "i16x8.sub", "i16x8.add_sat_s", "i16x8.add_sat_u", "i16x8.sub_sat_s",
        "i16x8.sub_sat_u", "v128.const", "i16x8.extract_lane_u", "local.set", "local.get",
        "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E54-minmax-avgr" =>
      [
        "i16x8.min_s", "i16x8.min_u", "i16x8.max_s", "i16x8.max_u", "i16x8.avgr_u",
        "v128.const", "i16x8.extract_lane_u", "local.set", "local.get", "i64.extend_i32_s",
        "i64.const", "i64.mul", "i64.add",
      ]
    "E54-mul" =>
      [
        "i16x8.mul", "v128.const", "i16x8.extract_lane_u", "local.set", "local.get",
        "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E54-q15mulr" =>
      [
        "i16x8.q15mulr_sat_s", "v128.const", "i16x8.extract_lane_u", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E54-shift-shl" =>
      [
        "i16x8.shl", "v128.const", "i32.const", "i16x8.extract_lane_u", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E54-shift-shr-s" =>
      [
        "i16x8.shr_s", "v128.const", "i32.const", "i16x8.extract_lane_u", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E54-shift-shr-u" =>
      [
        "i16x8.shr_u", "v128.const", "i32.const", "i16x8.extract_lane_u", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    // E55: SIMD S4e の i32x4 12 命令と i64x2 8 命令。各ケースで実行される
    // 命令とチェックサム畳み込み（extract_lane / i64.extend_i32_s / i64.add）を
    // 固定する。
    "E55-i32x4-unary" =>
      [
        "i32x4.abs", "i32x4.neg", "v128.const", "i32x4.extract_lane", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i32x4-addsub" =>
      [
        "i32x4.add", "i32x4.sub", "v128.const", "i32x4.extract_lane", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i32x4-mul" =>
      [
        "i32x4.mul", "v128.const", "i32x4.extract_lane", "local.set", "local.get",
        "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i32x4-minmax" =>
      [
        "i32x4.min_s", "i32x4.min_u", "i32x4.max_s", "i32x4.max_u", "v128.const",
        "i32x4.extract_lane", "local.set", "local.get", "i64.extend_i32_s", "i64.const",
        "i64.mul", "i64.add",
      ]
    "E55-i32x4-shift-shl" =>
      [
        "i32x4.shl", "v128.const", "i32.const", "i32x4.extract_lane", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i32x4-shift-shr-s" =>
      [
        "i32x4.shr_s", "v128.const", "i32.const", "i32x4.extract_lane", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i32x4-shift-shr-u" =>
      [
        "i32x4.shr_u", "v128.const", "i32.const", "i32x4.extract_lane", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i64x2-unary" =>
      [
        "i64x2.abs", "i64x2.neg", "v128.const", "i64x2.extract_lane", "local.set",
        "local.get", "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i64x2-addsub" =>
      [
        "i64x2.add", "i64x2.sub", "v128.const", "i64x2.extract_lane", "local.set",
        "local.get", "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i64x2-mul" =>
      [
        "i64x2.mul", "v128.const", "i64x2.extract_lane", "local.set", "local.get",
        "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i64x2-shift-shl" =>
      [
        "i64x2.shl", "v128.const", "i32.const", "i64x2.extract_lane", "local.set",
        "local.get", "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i64x2-shift-shr-s" =>
      [
        "i64x2.shr_s", "v128.const", "i32.const", "i64x2.extract_lane", "local.set",
        "local.get", "i64.const", "i64.mul", "i64.add",
      ]
    "E55-i64x2-shift-shr-u" =>
      [
        "i64x2.shr_u", "v128.const", "i32.const", "i64x2.extract_lane", "local.set",
        "local.get", "i64.const", "i64.mul", "i64.add",
      ]
    // E56: SIMD S4f の narrow 4・extend 12・extmul 12・extadd_pairwise 4・dot 1。
    // 各ケースで実行される命令とチェックサム畳み込み（extract_lane(_u) /
    // i64.extend_i32_s / i64.const / i64.mul / i64.add）を固定する。
    "E56-narrow-i8x16" =>
      [
        "i8x16.narrow_i16x8_s", "i8x16.narrow_i16x8_u", "v128.const", "i8x16.extract_lane_u",
        "local.set", "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E56-narrow-i16x8" =>
      [
        "i16x8.narrow_i32x4_s", "i16x8.narrow_i32x4_u", "v128.const", "i16x8.extract_lane_u",
        "local.set", "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E56-extend-i16x8" =>
      [
        "i16x8.extend_low_i8x16_s", "i16x8.extend_high_i8x16_s", "i16x8.extend_low_i8x16_u",
        "i16x8.extend_high_i8x16_u", "v128.const", "i16x8.extract_lane_u", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E56-extend-i32x4" =>
      [
        "i32x4.extend_low_i16x8_s", "i32x4.extend_high_i16x8_s", "i32x4.extend_low_i16x8_u",
        "i32x4.extend_high_i16x8_u", "v128.const", "i32x4.extract_lane", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E56-extend-i64x2" =>
      [
        "i64x2.extend_low_i32x4_s", "i64x2.extend_high_i32x4_s", "i64x2.extend_low_i32x4_u",
        "i64x2.extend_high_i32x4_u", "v128.const", "i64x2.extract_lane", "local.set",
        "local.get", "i64.const", "i64.mul", "i64.add",
      ]
    "E56-extmul-i16x8" =>
      [
        "i16x8.extmul_low_i8x16_s", "i16x8.extmul_high_i8x16_s", "i16x8.extmul_low_i8x16_u",
        "i16x8.extmul_high_i8x16_u", "v128.const", "i16x8.extract_lane_u", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E56-extmul-i32x4" =>
      [
        "i32x4.extmul_low_i16x8_s", "i32x4.extmul_high_i16x8_s", "i32x4.extmul_low_i16x8_u",
        "i32x4.extmul_high_i16x8_u", "v128.const", "i32x4.extract_lane", "local.set",
        "local.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    "E56-extmul-i64x2" =>
      [
        "i64x2.extmul_low_i32x4_s", "i64x2.extmul_high_i32x4_s", "i64x2.extmul_low_i32x4_u",
        "i64x2.extmul_high_i32x4_u", "v128.const", "i64x2.extract_lane", "local.set",
        "local.get", "i64.const", "i64.mul", "i64.add",
      ]
    "E56-extadd-i16x8" =>
      [
        "i16x8.extadd_pairwise_i8x16_s", "i16x8.extadd_pairwise_i8x16_u", "v128.const",
        "i16x8.extract_lane_u", "local.set", "local.get", "i64.extend_i32_s", "i64.const",
        "i64.mul", "i64.add",
      ]
    "E56-extadd-i32x4" =>
      [
        "i32x4.extadd_pairwise_i16x8_s", "i32x4.extadd_pairwise_i16x8_u", "v128.const",
        "i32x4.extract_lane", "local.set", "local.get", "i64.extend_i32_s", "i64.const",
        "i64.mul", "i64.add",
      ]
    "E56-dot-i16x8" =>
      [
        "i32x4.dot_i16x8_s", "v128.const", "i32x4.extract_lane", "local.set", "local.get",
        "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add",
      ]
    // E57: SIMD S5a の f32x4 / f64x2 float 36 命令。各ケースで実行される命令と
    // NaN 正規化付きチェックサム畳み込み（extract_lane / f32.ne or f64.ne /
    // select / reinterpret / i64.const / i64.mul / i64.add）を固定する。
    "E57-splat-lane-f32x4" =>
      [
        "f32x4.splat", "f32x4.extract_lane", "f32x4.replace_lane", "f32.const", "v128.const",
        "local.set", "local.get", "f32.ne", "select", "i32.const", "i32.reinterpret_f32",
        "i64.extend_i32_u", "i64.const", "i64.mul", "i64.add",
      ]
    "E57-splat-lane-f64x2" =>
      [
        "f64x2.splat", "f64x2.extract_lane", "f64x2.replace_lane", "f64.const", "v128.const",
        "local.set", "local.get", "f64.ne", "select", "i64.const", "i64.reinterpret_f64",
        "i64.mul", "i64.add",
      ]
    "E57-arith-f32x4" =>
      [
        "f32x4.abs", "f32x4.neg", "f32x4.sqrt", "f32x4.add", "f32x4.sub", "f32x4.mul",
        "f32x4.div", "f32x4.extract_lane", "v128.const", "local.set", "local.get",
        "f32.ne", "select", "i32.const", "i32.reinterpret_f32", "i64.extend_i32_u",
        "i64.const", "i64.mul", "i64.add",
      ]
    "E57-arith-f64x2" =>
      [
        "f64x2.abs", "f64x2.neg", "f64x2.sqrt", "f64x2.add", "f64x2.sub", "f64x2.mul",
        "f64x2.div", "f64x2.extract_lane", "v128.const", "local.set", "local.get",
        "f64.ne", "select", "i64.const", "i64.reinterpret_f64", "i64.mul", "i64.add",
      ]
    "E57-minmax-f32x4" =>
      [
        "f32x4.min", "f32x4.max", "f32x4.pmin", "f32x4.pmax", "f32x4.extract_lane",
        "v128.const", "local.set", "local.get", "f32.ne", "select", "i32.const",
        "i32.reinterpret_f32", "i64.extend_i32_u", "i64.const", "i64.mul", "i64.add",
      ]
    "E57-minmax-f64x2" =>
      [
        "f64x2.min", "f64x2.max", "f64x2.pmin", "f64x2.pmax", "f64x2.extract_lane",
        "v128.const", "local.set", "local.get", "f64.ne", "select", "i64.const",
        "i64.reinterpret_f64", "i64.mul", "i64.add",
      ]
    "E57-rounding-f32x4" =>
      [
        "f32x4.ceil", "f32x4.floor", "f32x4.trunc", "f32x4.nearest", "f32x4.extract_lane",
        "v128.const", "local.set", "local.get", "f32.ne", "select", "i32.const",
        "i32.reinterpret_f32", "i64.extend_i32_u", "i64.const", "i64.mul", "i64.add",
      ]
    "E57-rounding-f64x2" =>
      [
        "f64x2.ceil", "f64x2.floor", "f64x2.trunc", "f64x2.nearest", "f64x2.extract_lane",
        "v128.const", "local.set", "local.get", "f64.ne", "select", "i64.const",
        "i64.reinterpret_f64", "i64.mul", "i64.add",
      ]
    // E58: SIMD S5b の比較 12・変換 10。各ケースで実行される命令とチェックサム
    // 畳み込み（比較/整数系は i32x4.extract_lane + i64.extend_i32_u、浮動小数点系は
    // E57 と同じ NaN 正規化付きの f32/f64 extract_lane）を固定する。
    "E58-cmp-f32x4" =>
      [
        "f32x4.eq", "f32x4.ne", "f32x4.lt", "f32x4.gt", "f32x4.le", "f32x4.ge", "v128.const",
        "i32x4.extract_lane", "local.set", "local.get", "i64.extend_i32_u", "i64.const",
        "i64.mul", "i64.add",
      ]
    "E58-cmp-f64x2" =>
      [
        "f64x2.eq", "f64x2.ne", "f64x2.lt", "f64x2.gt", "f64x2.le", "f64x2.ge", "v128.const",
        "i32x4.extract_lane", "local.set", "local.get", "i64.extend_i32_u", "i64.const",
        "i64.mul", "i64.add",
      ]
    "E58-demote-f64x2" =>
      [
        "f32x4.demote_f64x2_zero", "v128.const", "local.set", "local.get", "f32x4.extract_lane",
        "f32.ne", "select", "i32.const", "i32.reinterpret_f32", "i64.extend_i32_u",
        "i64.const", "i64.mul", "i64.add",
      ]
    "E58-promote-f32x4" =>
      [
        "f64x2.promote_low_f32x4", "v128.const", "local.set", "local.get", "f64x2.extract_lane",
        "f64.ne", "select", "i64.const", "i64.reinterpret_f64", "i64.mul", "i64.add",
      ]
    "E58-convert-f32x4" =>
      [
        "f32x4.convert_i32x4_s", "f32x4.convert_i32x4_u", "v128.const", "local.set",
        "local.get", "f32x4.extract_lane", "f32.ne", "select", "i32.const", "i32.reinterpret_f32",
        "i64.extend_i32_u", "i64.const", "i64.mul", "i64.add",
      ]
    "E58-convert-f64x2" =>
      [
        "f64x2.convert_low_i32x4_s", "f64x2.convert_low_i32x4_u", "v128.const", "local.set",
        "local.get", "f64x2.extract_lane", "f64.ne", "select", "i64.const", "i64.reinterpret_f64",
        "i64.mul", "i64.add",
      ]
    "E58-trunc-sat-f32x4" =>
      [
        "i32x4.trunc_sat_f32x4_s", "i32x4.trunc_sat_f32x4_u", "v128.const", "local.set",
        "local.get", "i32x4.splat", "v128.xor", "i32x4.extract_lane", "i64.extend_i32_u",
        "i64.const", "i64.mul", "i64.add",
      ]
    "E58-trunc-sat-f64x2" =>
      [
        "i32x4.trunc_sat_f64x2_s_zero", "i32x4.trunc_sat_f64x2_u_zero", "v128.const",
        "local.set", "local.get", "i32x4.splat", "v128.xor", "i32x4.extract_lane",
        "i64.extend_i32_u", "i64.const", "i64.mul", "i64.add",
      ]
    // E59: Phase 7-global の scalar / v128 global get/set。ケースごとに実行
    // される global 命令・チェックサム畳み込み・SIMD 演算を固定する。
    "E59-scalar-const-get" =>
      [
        "global.get", "i64.extend_i32_s", "i64.const", "i64.mul", "i64.add", "i64.trunc_f32_s",
        "i64.trunc_f64_s",
      ]
    "E59-scalar-set-order" =>
      [
        "global.get", "global.set", "drop", "i32.add", "i32.mul", "i32.sub", "i64.extend_i32_s",
        "i64.add", "f32.add", "f64.add", "i64.trunc_f32_s", "i64.trunc_f64_s",
      ]
    "E59-scalar-bits" =>
      [
        "global.get", "global.set", "i32.reinterpret_f32", "i64.reinterpret_f64",
        "i64.extend_i32_u", "i64.const", "i64.mul", "i64.add", "f32.const", "f64.const",
      ]
    "E59-v128-get-simd" =>
      [
        "global.get", "i32x4.add", "i32x4.mul", "local.set", "local.get", "i32x4.extract_lane",
        "i64.extend_i32_u", "i64.const", "i64.mul", "i64.add",
      ]
    "E59-v128-set-roundtrip" =>
      [
        "global.get", "global.set", "i32x4.add", "v128.xor", "i32x4.extract_lane",
        "local.set", "local.get", "i64.extend_i32_u", "i64.const", "i64.mul", "i64.add",
      ]
    "E59-v128-dce-order" =>
      [
        "global.get", "global.set", "v128.const", "drop", "i32x4.extract_lane", "local.set",
        "local.get", "i64.extend_i32_u", "i64.const", "i64.mul", "i64.add",
      ]
    // E60: SIMD S6b の signaling NaN quieting。整数 lane 抽出の quiet 検査 fold
    // （i32x4.extract_lane / i64x2.extract_lane・NaN/quiet 判定・select・
    // i64.extend_i32_u・i64.const/mul/add）と各演算を固定する。
    "E60-quiet-f32x4" =>
      [
        "f32x4.min", "f32x4.max", "f32x4.ceil", "f32x4.floor", "f32x4.trunc", "f32x4.nearest",
        "v128.const", "local.set", "local.get", "i32x4.extract_lane", "i32.const",
        "i32.and", "i32.gt_u", "select", "i64.extend_i32_u", "i64.const", "i64.mul",
        "i64.add",
      ]
    "E60-quiet-f64x2" =>
      [
        "f64x2.min", "f64x2.max", "f64x2.ceil", "f64x2.floor", "f64x2.trunc", "f64x2.nearest",
        "v128.const", "local.set", "local.get", "i64x2.extract_lane", "i64.const",
        "i64.and", "i64.gt_u", "i64.eqz", "i32.eqz", "select", "i64.mul", "i64.add",
      ]
    "E60-pminpmax-f32x4" =>
      [
        "f32x4.pmin", "f32x4.pmax", "v128.const", "local.set", "local.get", "i32x4.extract_lane",
        "i64.extend_i32_u", "i64.const", "i64.mul", "i64.add",
      ]
    "E60-pminpmax-f64x2" =>
      [
        "f64x2.pmin", "f64x2.pmax", "v128.const", "local.set", "local.get", "i64x2.extract_lane",
        "i64.const", "i64.mul", "i64.add",
      ]
    // E62: Phase 7-indirect の call_indirect。各ケースで実行される命令と
    // チェックサム畳み込み・trap 前の命令を固定する。
    "E62-indirect-scalar-types" =>
      [
        "call_indirect", "i32.add", "i64.add", "i64.mul", "i64.xor", "f32.mul", "f64.mul",
        "i64.extend_i32_s", "i64.extend_i32_u", "i32.reinterpret_f32", "i64.reinterpret_f64",
      ]
    "E62-indirect-v128" =>
      [
        "call_indirect", "i32x4.splat", "i32x4.add", "v128.xor", "v128.const", "i32x4.extract_lane",
        "i64.extend_i32_u", "i64.mul", "i64.add",
      ]
    "E62-indirect-arg-order" =>
      ["call_indirect", "global.set", "global.get", "i32.mul", "i32.add"]
    "E62-indirect-recursion" =>
      [
        "call_indirect", "if", "i32.eqz", "i32.le_s", "i32.mul", "i32.sub", "i64.mul",
      ]
    "E62-indirect-callee-global-mem" =>
      [
        "call_indirect", "i32.store", "i32.load", "global.set", "global.get", "i64.mul",
      ]
    "E62-indirect-trap-oob"
    | "E62-indirect-trap-oob-neg"
    | "E62-indirect-trap-uninitialized" => ["call_indirect", "local.get"]
    "E62-indirect-trap-mismatch" => ["call_indirect", "local.get"]
    // E63: SIMD S7b の v128 メモリデータ束縛と memory.grow 後の再読込。
    // call-free ループは v128.load/store + 畳み込み、grow 系は call/call_indirect と
    // v128.load/store + 畳み込みを固定する（grow callee は Legacy のため op 統計は
    // SSA caller 側のみに載る）。
    "E63-callfree-loop-v128" =>
      [
        "v128.load", "v128.store", "i32x4.extract_lane", "i64.extend_i32_u", "i64.mul",
        "i64.add", "i64.const", "i32.ge_s", "br_if", "br", "i32.shl", "i32.add",
        "i32.wrap_i64",
      ]
    "E63-grow-call-v128" =>
      [
        "call", "v128.const", "v128.store", "v128.load", "i32x4.extract_lane", "i64.extend_i32_u",
        "i64.mul", "i64.add",
      ]
    "E63-grow-callee-v128" =>
      [
        "call", "v128.const", "v128.store", "v128.load", "i32x4.extract_lane", "i64.extend_i32_u",
        "i64.mul", "i64.add",
      ]
    "E63-indirect-grow-v128" =>
      [
        "call_indirect", "v128.const", "v128.store", "v128.load", "i32x4.extract_lane",
        "i64.extend_i32_u", "i64.mul", "i64.add",
      ]
    // E67: atomic 67 命令の統計（SIMD とは別の mnemonic 群として集計される）。
    "E67-atomic-load-store" =>
      [
        "i32.atomic.load", "i64.atomic.load", "i32.atomic.load8_u", "i32.atomic.load16_u",
        "i64.atomic.load8_u", "i64.atomic.load16_u", "i64.atomic.load32_u", "i32.atomic.store",
        "i64.atomic.store", "i32.atomic.store8", "i32.atomic.store16", "i64.atomic.store8",
        "i64.atomic.store16", "i64.atomic.store32",
      ]
    "E67-atomic-rmw" => e2e_e67_rmw_expected_ops()
    "E67-atomic-cmpxchg" =>
      [
        "i32.atomic.rmw.cmpxchg", "i64.atomic.rmw.cmpxchg", "i32.atomic.rmw8.cmpxchg_u",
        "i32.atomic.rmw16.cmpxchg_u", "i64.atomic.rmw8.cmpxchg_u", "i64.atomic.rmw16.cmpxchg_u",
        "i64.atomic.rmw32.cmpxchg_u",
      ]
    "E67-atomic-wait-notify-fence" =>
      [
        "memory.atomic.wait32", "memory.atomic.wait64", "memory.atomic.notify", "atomic.fence",
      ]
    "E67-atomic-trap-unaligned" | "E67-atomic-trap-oob" => ["i32.atomic.load"]
    "E67-atomic-unshared" =>
      [
        "i32.atomic.store", "i32.atomic.load", "i32.atomic.rmw.add", "i32.atomic.rmw8.xor_u",
        "i32.atomic.load8_u", "i32.atomic.rmw.cmpxchg", "i64.atomic.store", "i64.atomic.rmw.xchg",
        "i64.atomic.load", "memory.atomic.notify", "atomic.fence",
      ]
    _ => []
  }
}

///|
/// Node engine オラクルが実行する export 名。通常は "f"。S2 の E42 は
/// 元 Wasm の export "f" が v128 引数/戻りを持つため JS engine から呼べない
/// （WebAssembly JS API は v128 を境界で扱わない）。同じ lane 演算を行う
/// i32 戻り関数 "g" をオラクルとして実行し、runner（export "f"）と比較する。
fn e2e_oracle_export(id : String) -> String {
  if id == "E42" {
    "g"
  } else {
    "f"
  }
}

///|
/// Node engine オラクルへ渡す引数 spec。E42 のオラクル export "g" は引数を
/// 取らないため空（runner 側の v128 引数は runner が構築する）。
fn e2e_oracle_arg_specs(
  id : String,
  runner_specs : Array[String],
) -> Array[String] {
  if id == "E42" {
    []
  } else {
    runner_specs
  }
}

///|
/// 期待 op 名がすべて `ssa_op_counts` に件数 > 0 で現れるか。
fn e2e_ops_match(
  stats : @w2m.TranspileStats,
  expected_ops : Array[String],
) -> Bool {
  for op in expected_ops {
    let mut found = false
    for pair in stats.ssa_op_counts {
      let (k, n) = pair
      if k == op && n > 0 {
        found = true
      }
    }
    if !found {
      return false
    }
  }
  true
}

///|
fn e2e_run_reject(c : E2eCase, o : CaseOutcome, case_dir : String) -> Unit {
  let mod_name = "ssa_e2e_" + e2e_sanitize(c.id)
  let reject_msg : String? = try {
    let m = @w2m.decode(c.bytes)
    let cfg : @w2m.TranspileConfig = @w2m.TranspileConfig::default(mod_name)
    let ssa : @w2m.SsaOptions = { simplify: [], verify_each_pass: false, }
    let _ = @w2m.transpile_with_ssa(m, cfg, ssa)
    None
  } catch {
    e => Some("\{e}")
  }
  o.check(reject_msg is Some(_), "strict raised TranspileError")
  match reject_msg {
    Some(msg) => {
      o.reject_message = Some(msg)
      let expected_ok = match c.expected_error {
        Some(s) => msg.contains(s)
        None => true
      }
      o.check(
        msg.contains("strict SSA") && expected_ok,
        "strict error identifies the unsupported instruction: \{msg}",
      )
    }
    None => o.check(false, "strict error message missing")
  }
  let files = @sys.list_dir(case_dir)
  o.check(
    !@sys.is_file(@common.path_join(case_dir, "moon.mod")) &&
    files.length() == 1 &&
    files[0] == "input.wasm",
    "no generated output after strict error (files=\{files.length()})",
  )
}

///|
/// 生成ファイル列から suffix 一致の内容を返す（E47 のランタイム静的検査用）。
fn e2e_find_generated(
  files : Array[@w2m.GeneratedFile],
  suffix : String,
) -> String? {
  for f in files {
    if f.path.has_suffix(suffix) {
      return Some(f.content)
    }
  }
  None
}

///|
/// 生成された `rt/memory.mbt` の checked store が「境界検査（abort）→
/// 書き込み（unchecked）」の順であることを静的に確認する。
///
/// E47 の runner は Runtime の trap が `abort` でプロセス終了するため、
/// trap 後のメモリを同一プロセスで観測できない。この検査は、実際に生成・
/// ビルドされるランタイムが部分書き込みをしない構造であることを回帰的に
/// 固定する（Node の trap 後メモリ検査と対になる）。
fn e2e_memory_store_guard_ok(rt_src : String, method_name : String) -> Bool {
  let decl = "pub fn Memory::" +
    method_name +
    "(self : Memory, addr : Int, val : Int) -> Unit {"
  match rt_src.find(decl) {
    Some(start) => {
      let tail = rt_src.unsafe_substring(
        start=start + decl.length(),
        end=rt_src.length(),
      )
      let end = match tail.find("pub fn Memory::") {
        Some(rel) => start + decl.length() + rel
        None => rt_src.length()
      }
      let block = rt_src.unsafe_substring(start~, end~)
      let abort_idx = block.find("wasm trap: out of bounds memory access")
      let write_idx = block.find(method_name + "_unchecked")
      match (abort_idx, write_idx) {
        (Some(a), Some(w)) => a < w
        _ => false
      }
    }
    None => false
  }
}

///|
/// E47 部分 store 不変ケースの trap 後メモリ期待値（65532..65535 の 4 バイト）。
/// 初期値 `AA BB CC DD` に成功した store8(65534, 0x11) だけが反映される。
fn e2e_e47_partial_expected_mem() -> String {
  "aabb11dd"
}

///|
/// E48 部分 store 不変ケースの trap 後メモリ期待値（65520..65535 の 16 バイト）。
/// OOB な v128.store(65521) は 16B のどこか 1 バイトでもはみ出すため、
/// 初期データが 1 バイトも変わらない。
fn e2e_e48_partial_expected_mem() -> String {
  "aabbccddeeff11223344556677889900"
}

///|
/// E48: 生成された chunk の v128.load / v128.store が `check_v128` を経由して
/// いることの静的検査。`@simd.*` の実アクセスは境界検査を持たないため、
/// 16B 幅の検査（`Memory::check_v128`）を通してから呼ぶ契約を固定する。
/// S7b: v128 メモリ式のデータ配列は関数先頭で束縛された `_w2m_mem_data` を
/// 参照する（呼び出しを含まない E48 は immutable 束縛、再読込なし）。
fn e2e_v128_mem_checked_ok(src : String, store : Bool) -> Bool {
  if store {
    src.contains("@simd.v128_store(_w2m_mem_data, rt.mem.check_v128(")
  } else {
    src.contains("@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(")
  }
}

///|
/// E48: 生成された `rt/memory.mbt` の `Memory::check_v128` が
/// 「16B 幅の境界式（`byte_len - 16`）→ OOB abort → アドレス返却」の順で、
/// メモリへの書き込みを一切含まないことの静的検査。
fn e2e_check_v128_guard_ok(rt_src : String) -> Bool {
  let decl = "pub fn Memory::check_v128(self : Memory, addr : Int) -> Int32 {"
  match rt_src.find(decl) {
    Some(start) => {
      let tail = rt_src.unsafe_substring(
        start=start + decl.length(),
        end=rt_src.length(),
      )
      let end = match tail.find("pub fn Memory::") {
        Some(rel) => start + decl.length() + rel
        None => rt_src.length()
      }
      let block = rt_src.unsafe_substring(start~, end~)
      let limit_idx = block.find("self.byte_len - 16")
      let abort_idx = block.find("wasm trap: out of bounds memory access")
      let writes = block.contains("unsafe_set(") || block.contains("self.data[")
      match (limit_idx, abort_idx) {
        (Some(l), Some(a)) => l < a && !writes
        _ => false
      }
    }
    None => false
  }
}

///|
/// E49: 生成された chunk の `@simd.<call>(_w2m_mem_data, rt.mem.check_bytes(`
/// 呼び出しが正しいアクセス幅を渡していることの静的検査。`lane` が true なら
/// lane 命令（`check_bytes(@rt.mem_addr(...), <width>), vec, lane)`）の形、
/// false なら幅付き load（`check_bytes(@rt.mem_addr(...), <width>))`）の形を
/// 要求する。
/// S7b: v128 メモリ式のデータ配列は関数先頭で束縛された `_w2m_mem_data` を
/// 参照する（呼び出しを含まない E49 は immutable 束縛、再読込なし）。
fn e2e_e49_call_checked(
  src : String,
  call : String,
  width : Int32,
  lane : Bool,
) -> Bool {
  let key = "@simd." + call + "(_w2m_mem_data, rt.mem.check_bytes("
  match src.find(key) {
    Some(start) => {
      let tail = src.unsafe_substring(
        start=start + key.length(),
        end=src.length(),
      )
      let line_end = match tail.find("\n") {
        Some(i) => i
        None => tail.length()
      }
      let rest = tail.unsafe_substring(start=0, end=line_end)
      let suffix = if lane {
        "), " + width.to_string() + "), "
      } else {
        "), " + width.to_string() + "))"
      }
      match rest.find(suffix) {
        Some(_) => true
        None => false
      }
    }
    None => false
  }
}

///|
/// E49: ケースごとに生成コードへ現れるべき `check_bytes` 経由の `@simd.*`
/// 呼び出しと幅・lane 形の一覧。空配列なら静的検査なし。
fn e2e_e49_expected_checked_calls(id : String) -> Array[(String, Int32, Bool)] {
  match id {
    "E49-extend" =>
      [
        ("v128_load8x8_s", 8, false),
        ("v128_load8x8_u", 8, false),
        ("v128_load16x4_s", 8, false),
        ("v128_load16x4_u", 8, false),
        ("v128_load32x2_s", 8, false),
        ("v128_load32x2_u", 8, false),
      ]
    "E49-splat" =>
      [
        ("v128_load8_splat", 1, false),
        ("v128_load16_splat", 2, false),
        ("v128_load32_splat", 4, false),
        ("v128_load64_splat", 8, false),
      ]
    "E49-zero" =>
      [("v128_load32_zero", 4, false), ("v128_load64_zero", 8, false)]
    "E49-lane-load" =>
      [
        ("v128_load8_lane", 1, true),
        ("v128_load16_lane", 2, true),
        ("v128_load32_lane", 4, true),
        ("v128_load64_lane", 8, true),
      ]
    "E49-lane-store" | "E49-last-valid-lane" =>
      [
        ("v128_store8_lane", 1, true),
        ("v128_store16_lane", 2, true),
        ("v128_store32_lane", 4, true),
        ("v128_store64_lane", 8, true),
      ]
    "E49-partial-lane-store-unchanged" => [("v128_store64_lane", 8, true)]
    _ => []
  }
}

///|
/// E49: 生成された `rt/memory.mbt` の `Memory::check_bytes` が
/// 「幅込み境界式（`byte_len - width`）→ OOB abort → アドレス返却」の順で、
/// メモリへの書き込みを一切含まないことの静的検査。
fn e2e_check_bytes_guard_ok(rt_src : String) -> Bool {
  let decl = "pub fn Memory::check_bytes(self : Memory, addr : Int, width : Int) -> Int32 {"
  match rt_src.find(decl) {
    Some(start) => {
      let tail = rt_src.unsafe_substring(
        start=start + decl.length(),
        end=rt_src.length(),
      )
      let end = match tail.find("pub fn Memory::") {
        Some(rel) => start + decl.length() + rel
        None => rt_src.length()
      }
      let block = rt_src.unsafe_substring(start~, end~)
      let limit_idx = block.find("self.byte_len - width")
      let abort_idx = block.find("wasm trap: out of bounds memory access")
      let writes = block.contains("unsafe_set(") || block.contains("self.data[")
      match (limit_idx, abort_idx) {
        (Some(l), Some(a)) => l < a && !writes
        _ => false
      }
    }
    None => false
  }
}

///|
/// E49 部分 lane store 不変ケースの trap 後メモリ期待値（65520..65535 の 16 バイト）。
/// OOB な v128.store64_lane(65529) は 8B のどこか 1 バイトでもはみ出すため、
/// 初期データが 1 バイトも変わらない。
fn e2e_e49_partial_expected_mem() -> String {
  "aabbccddeeff11223344556677889900"
}

///|
/// hex 文字列比較（self-check 用に、期待値を 1 文字改ざんすると必ず不一致に
/// なることを確認できる形にしておく）。
fn e2e_mem_hex_match(actual : String, expected : String) -> Bool {
  actual == expected
}

///|
/// 16 進文字列の末尾 1 文字を別の nibble に改ざんする（self-check 用）。
fn e2e_tamper_hex(s : String) -> String {
  let n = s.length()
  if n == 0 {
    return "tampered"
  }
  let last = s.get_char(n - 1).unwrap()
  s.unsafe_substring(start=0, end=n - 1) + (if last == '0' { "1" } else { "0" })
}

///|
/// E51: 生成コード中の最初の `@simd.<name>(` 呼び出しの引数リスト（括弧内）を
/// 返す。S4a 7 命令の引数は変数参照と十進リテラルだけなので、最初の `)` が
/// その呼び出しの終端になる。
fn e2e_simd_call_args(src : String, name : String) -> String? {
  let key = if name.has_prefix("_w2m_") {
    name + "("
  } else {
    "@simd." + name + "("
  }
  match src.find(key) {
    None => None
    Some(start) => {
      let tail = src.unsafe_substring(
        start=start + key.length(),
        end=src.length(),
      )
      match tail.find(")") {
        Some(i) => Some(tail.unsafe_substring(start=0, end=i))
        None => None
      }
    }
  }
}

///|
/// E51: カンマ区切りの引数リストを trim して分割する（空文字列は 1 要素）。
fn e2e_split_args(s : String) -> Array[String] {
  let out : Array[String] = []
  let mut start = 0
  for i = 0; i < s.length(); i = i + 1 {
    if s.get_char(i).unwrap() == ',' {
      out.push(@common.trim_ascii(s.unsafe_substring(start~, end=i)))
      start = i + 1
    }
  }
  out.push(@common.trim_ascii(s.unsafe_substring(start~, end=s.length())))
  out
}

///|
/// E51: S4a 7 命令の生成コード契約の静的検査。
/// - logic: `v128_not` / `v128_and_` / `v128_andnot` / `v128_or_` の 4 呼び出し
/// - bitselect: `v128_bitselect` の引数 3 個（a, b, mask の順）
/// - shuffle: `i8x16_shuffle` の引数 18 個（a, b + 16 lane）。先頭 4 lane 即値が
///   0/15/16/31 の順（2 入力の境界選択の固定）
/// - swizzle: `i8x16_swizzle` の引数 2 個（a, indices）
fn e2e_e51_generated_ok(id : String, src : String) -> Bool {
  if id == "E51-logic" {
    src.contains("@simd.v128_not(") &&
    src.contains("@simd.v128_and_(") &&
    src.contains("@simd.v128_andnot(") &&
    src.contains("@simd.v128_or_(")
  } else if id == "E51-bitselect" {
    match e2e_simd_call_args(src, "v128_bitselect") {
      Some(args) => e2e_split_args(args).length() == 3
      None => false
    }
  } else if id == "E51-shuffle" {
    match e2e_simd_call_args(src, "i8x16_shuffle") {
      Some(args) => {
        let parts = e2e_split_args(args)
        parts.length() == 18 &&
        parts[2] == "0" &&
        parts[3] == "15" &&
        parts[4] == "16" &&
        parts[5] == "31"
      }
      None => false
    }
  } else if id == "E51-swizzle" {
    match e2e_simd_call_args(src, "i8x16_swizzle") {
      Some(args) => e2e_split_args(args).length() == 2
      None => false
    }
  } else {
    true
  }
}

///|
/// E52: S4b 各ケースで生成コードに現れるべき `@simd.<api>` 呼び出しと
/// 引数個数。shift は 1 関数内で count 7 個分の呼び出しが 7 回出る。
fn e2e_e52_api_calls(id : String) -> Array[(String, Int32)] {
  match id {
    "E52-unary" => [("i8x16_abs", 1), ("i8x16_neg", 1), ("i8x16_popcnt", 1)]
    "E52-addsub" =>
      [
        ("i8x16_add", 2),
        ("i8x16_sub", 2),
        ("i8x16_add_sat_s", 2),
        ("i8x16_add_sat_u", 2),
        ("i8x16_sub_sat_s", 2),
        ("i8x16_sub_sat_u", 2),
      ]
    "E52-minmax-avgr" =>
      [
        ("i8x16_min_s", 2),
        ("i8x16_min_u", 2),
        ("i8x16_max_s", 2),
        ("i8x16_max_u", 2),
        ("i8x16_avgr_u", 2),
      ]
    "E52-shift-shl" => [("i8x16_shl", 2)]
    "E52-shift-shr-s" => [("i8x16_shr_s", 2)]
    "E52-shift-shr-u" => [("i8x16_shr_u", 2)]
    _ => []
  }
}

///|
/// E52: 生成コード中の `@simd.<name>(...)` を全出現検査する。
/// - 各呼び出しの引数個数が `nargs` に一致する
/// - 出現回数が `expect_count` に一致する（shift は 7 count 分の 7 回）
/// - shift 呼び出しは呼び出し側の `&` マスクを付けず、i32 の shift 値を
///   そのまま第 2 引数へ渡す（mod 8 は MoonBit simd ライブラリ側の契約）
fn e2e_e52_calls_ok(
  src : String,
  name : String,
  nargs : Int32,
  expect_count : Int32,
) -> Bool {
  let key = if name.has_prefix("_w2m_") {
    name + "("
  } else {
    "@simd." + name + "("
  }
  let is_shift = name == "i8x16_shl" ||
    name == "i8x16_shr_s" ||
    name == "i8x16_shr_u"
  let mut rest = src
  let mut count = 0
  while true {
    match rest.find(key) {
      Some(idx) => {
        count += 1
        let after_key = rest.unsafe_substring(
          start=idx + key.length(),
          end=rest.length(),
        )
        match after_key.find(")") {
          Some(close) => {
            let args = after_key.unsafe_substring(start=0, end=close)
            if e2e_split_args(args).length() != nargs {
              return false
            }
            if is_shift && args.contains("&") {
              return false
            }
            rest = after_key.unsafe_substring(
              start=close + 1,
              end=after_key.length(),
            )
          }
          None => return false
        }
      }
      None => break
    }
  }
  count == expect_count
}

///|
/// E52: S4b 17 命令の生成コード契約の静的検査。
/// - unary/addsub/minmax-avgr: 各 API 呼び出しが 1 回ずつ・引数個数どおり
/// - shift: `@simd.i8x16_shl/shr_s/shr_u` が 7 count 分の 7 回現れ、
///   いずれも `&` を含まない（ライブラリ側 `shift & 7` に委ねる生成形）
fn e2e_e52_generated_ok(id : String, src : String) -> Bool {
  let calls = e2e_e52_api_calls(id)
  if calls.length() == 0 {
    return true
  }
  let shift_case = id.has_prefix("E52-shift-")
  for entry in calls {
    let (name, nargs) = entry
    let expect_count = if shift_case { 7 } else { 1 }
    if !e2e_e52_calls_ok(src, name, nargs, expect_count) {
      return false
    }
  }
  true
}

///|
/// E53: S4c 各ケースで生成コードに現れるべき `@simd.<api>` 呼び出し。
/// 36 命令すべて 2 引数（value, other）。i64x2 は 2 組の入力対を適用するため、
/// 各 API が 2 回現れる。
fn e2e_e53_api_calls(id : String) -> Array[(String, Int32)] {
  match id {
    "E53-i8x16" =>
      [
        ("i8x16_eq", 2),
        ("i8x16_ne", 2),
        ("i8x16_lt_s", 2),
        ("i8x16_lt_u", 2),
        ("i8x16_gt_s", 2),
        ("i8x16_gt_u", 2),
        ("i8x16_le_s", 2),
        ("i8x16_le_u", 2),
        ("i8x16_ge_s", 2),
        ("i8x16_ge_u", 2),
      ]
    "E53-i16x8" =>
      [
        ("i16x8_eq", 2),
        ("i16x8_ne", 2),
        ("i16x8_lt_s", 2),
        ("i16x8_lt_u", 2),
        ("i16x8_gt_s", 2),
        ("i16x8_gt_u", 2),
        ("i16x8_le_s", 2),
        ("i16x8_le_u", 2),
        ("i16x8_ge_s", 2),
        ("i16x8_ge_u", 2),
      ]
    "E53-i32x4" =>
      [
        ("i32x4_eq", 2),
        ("i32x4_ne", 2),
        ("i32x4_lt_s", 2),
        ("i32x4_lt_u", 2),
        ("i32x4_gt_s", 2),
        ("i32x4_gt_u", 2),
        ("i32x4_le_s", 2),
        ("i32x4_le_u", 2),
        ("i32x4_ge_s", 2),
        ("i32x4_ge_u", 2),
      ]
    "E53-i64x2" =>
      [
        ("i64x2_eq", 2),
        ("i64x2_ne", 2),
        ("i64x2_lt_s", 2),
        ("i64x2_gt_s", 2),
        ("i64x2_le_s", 2),
        ("i64x2_ge_s", 2),
      ]
    _ => []
  }
}

///|
/// E53: 生成コード中の `@simd.<name>(...)` を全出現検査する。
/// - 各呼び出しの引数個数が `nargs`（2）に一致する
/// - 出現回数が `expect_count` に一致する
/// - 呼び出し直後に `.` メソッド（`.reinterpret_as_int()` 等の int 化）が
///   付いていない（比較結果は V128 のマスクのまま）
fn e2e_e53_calls_ok(
  src : String,
  name : String,
  nargs : Int32,
  expect_count : Int32,
) -> Bool {
  let key = if name.has_prefix("_w2m_") {
    name + "("
  } else {
    "@simd." + name + "("
  }
  let mut rest = src
  let mut count = 0
  while true {
    match rest.find(key) {
      Some(idx) => {
        count += 1
        let after_key = rest.unsafe_substring(
          start=idx + key.length(),
          end=rest.length(),
        )
        match after_key.find(")") {
          Some(close) => {
            let args = after_key.unsafe_substring(start=0, end=close)
            if e2e_split_args(args).length() != nargs {
              return false
            }
            if close + 1 < after_key.length() {
              let next = after_key.get_char(close + 1).unwrap()
              if next == '.' {
                return false
              }
            }
            rest = after_key.unsafe_substring(
              start=close + 1,
              end=after_key.length(),
            )
          }
          None => return false
        }
      }
      None => break
    }
  }
  count == expect_count
}

///|
/// E53: S4c 36 命令の生成コード契約の静的検査。
/// - i8x16/i16x8/i32x4: 10 演算の実 API が各 1 回・2 引数で現れる
/// - i64x2: 符号付き 6 演算の実 API が各 2 回（入力対 2 組）・2 引数で現れる
/// - いずれも結果を int 化する `.reinterpret...` が付かない
fn e2e_e53_generated_ok(id : String, src : String) -> Bool {
  let calls = e2e_e53_api_calls(id)
  if calls.length() == 0 {
    return true
  }
  let expect_count = if id == "E53-i64x2" { 2 } else { 1 }
  for entry in calls {
    let (name, nargs) = entry
    if !e2e_e53_calls_ok(src, name, nargs, expect_count) {
      return false
    }
  }
  true
}

///|
/// E54: S4d 各ケースで生成コードに現れるべき `@simd.<api>` 呼び出しと
/// 引数個数。shift は 1 関数内で count 7 個分の呼び出しが 7 回出る。
fn e2e_e54_api_calls(id : String) -> Array[(String, Int32)] {
  match id {
    "E54-unary" => [("i16x8_abs", 1), ("i16x8_neg", 1)]
    "E54-addsub" =>
      [
        ("i16x8_add", 2),
        ("i16x8_sub", 2),
        ("i16x8_add_sat_s", 2),
        ("i16x8_add_sat_u", 2),
        ("i16x8_sub_sat_s", 2),
        ("i16x8_sub_sat_u", 2),
      ]
    "E54-minmax-avgr" =>
      [
        ("i16x8_min_s", 2),
        ("i16x8_min_u", 2),
        ("i16x8_max_s", 2),
        ("i16x8_max_u", 2),
        ("i16x8_avgr_u", 2),
      ]
    "E54-mul" => [("i16x8_mul", 2)]
    "E54-q15mulr" => [("i16x8_q15mulr_sat_s", 2)]
    "E54-shift-shl" => [("i16x8_shl", 2)]
    "E54-shift-shr-s" => [("i16x8_shr_s", 2)]
    "E54-shift-shr-u" => [("i16x8_shr_u", 2)]
    _ => []
  }
}

///|
/// E54: 生成コード中の `@simd.<name>(...)` を全出現検査する。
/// - 各呼び出しの引数個数が `nargs` に一致する
/// - 出現回数が `expect_count` に一致する（shift は 7 count 分の 7 回）
/// - shift 呼び出しは呼び出し側の `&` マスクを付けず、i32 の shift 値を
///   そのまま第 2 引数へ渡す（mod 16 は MoonBit simd ライブラリ側の契約）
/// - 結果を `.reinterpret_as_int()` 等で int 化していない（V128 のまま）
fn e2e_e54_calls_ok(
  src : String,
  name : String,
  nargs : Int32,
  expect_count : Int32,
) -> Bool {
  let key = if name.has_prefix("_w2m_") {
    name + "("
  } else {
    "@simd." + name + "("
  }
  let is_shift = name == "i16x8_shl" ||
    name == "i16x8_shr_s" ||
    name == "i16x8_shr_u"
  let mut rest = src
  let mut count = 0
  while true {
    match rest.find(key) {
      Some(idx) => {
        count += 1
        let after_key = rest.unsafe_substring(
          start=idx + key.length(),
          end=rest.length(),
        )
        match after_key.find(")") {
          Some(close) => {
            let args = after_key.unsafe_substring(start=0, end=close)
            if e2e_split_args(args).length() != nargs {
              return false
            }
            if is_shift && args.contains("&") {
              return false
            }
            if close + 1 < after_key.length() {
              let next = after_key.get_char(close + 1).unwrap()
              if next == '.' {
                return false
              }
            }
            rest = after_key.unsafe_substring(
              start=close + 1,
              end=after_key.length(),
            )
          }
          None => return false
        }
      }
      None => break
    }
  }
  count == expect_count
}

///|
/// E54: S4d 18 命令の生成コード契約の静的検査。
/// - unary/addsub/minmax-avgr/mul/q15mulr: 各 API 呼び出しが 1 回ずつ・
///   引数個数どおり（1 引数は abs/neg、他は 2 引数）
/// - shift: `@simd.i16x8_shl/shr_s/shr_u` が 7 count 分の 7 回現れ、
///   いずれも `&` を含まない（ライブラリ側 `shift & 15` に委ねる生成形）
fn e2e_e54_generated_ok(id : String, src : String) -> Bool {
  let calls = e2e_e54_api_calls(id)
  if calls.length() == 0 {
    return true
  }
  let shift_case = id.has_prefix("E54-shift-")
  for entry in calls {
    let (name, nargs) = entry
    let expect_count = if shift_case { 7 } else { 1 }
    if !e2e_e54_calls_ok(src, name, nargs, expect_count) {
      return false
    }
  }
  true
}

///|
/// E55: S4e 各ケースで生成コードに現れるべき `@simd.<api>` 呼び出しと
/// 引数個数。shift は 1 関数内で count 7 個分の呼び出しが 7 回出る。
fn e2e_e55_api_calls(id : String) -> Array[(String, Int32)] {
  match id {
    "E55-i32x4-unary" => [("i32x4_abs", 1), ("i32x4_neg", 1)]
    "E55-i32x4-addsub" => [("i32x4_add", 2), ("i32x4_sub", 2)]
    "E55-i32x4-mul" => [("i32x4_mul", 2)]
    "E55-i32x4-minmax" =>
      [
        ("i32x4_min_s", 2),
        ("i32x4_min_u", 2),
        ("i32x4_max_s", 2),
        ("i32x4_max_u", 2),
      ]
    "E55-i32x4-shift-shl" => [("i32x4_shl", 2)]
    "E55-i32x4-shift-shr-s" => [("i32x4_shr_s", 2)]
    "E55-i32x4-shift-shr-u" => [("i32x4_shr_u", 2)]
    "E55-i64x2-unary" => [("i64x2_abs", 1), ("i64x2_neg", 1)]
    "E55-i64x2-addsub" => [("i64x2_add", 2), ("i64x2_sub", 2)]
    "E55-i64x2-mul" => [("i64x2_mul", 2)]
    "E55-i64x2-shift-shl" => [("i64x2_shl", 2)]
    "E55-i64x2-shift-shr-s" => [("i64x2_shr_s", 2)]
    "E55-i64x2-shift-shr-u" => [("i64x2_shr_u", 2)]
    _ => []
  }
}

///|
/// E55: 生成コード中の `@simd.<name>(...)` を全出現検査する。
/// - 各呼び出しの引数個数が `nargs` に一致する
/// - 出現回数が `expect_count` に一致する（shift は 7 count 分の 7 回）
/// - shift 呼び出しは呼び出し側の `&` マスクを付けず、i32 の shift 値を
///   そのまま第 2 引数へ渡す（mod 32 / mod 64 は MoonBit simd ライブラリ側の契約）
/// - 結果を `.reinterpret_as_int()` 等で int 化していない（V128 のまま）
fn e2e_e55_calls_ok(
  src : String,
  name : String,
  nargs : Int32,
  expect_count : Int32,
) -> Bool {
  let key = if name.has_prefix("_w2m_") {
    name + "("
  } else {
    "@simd." + name + "("
  }
  let is_shift = name == "i32x4_shl" ||
    name == "i32x4_shr_s" ||
    name == "i32x4_shr_u" ||
    name == "i64x2_shl" ||
    name == "i64x2_shr_s" ||
    name == "i64x2_shr_u"
  let mut rest = src
  let mut count = 0
  while true {
    match rest.find(key) {
      Some(idx) => {
        count += 1
        let after_key = rest.unsafe_substring(
          start=idx + key.length(),
          end=rest.length(),
        )
        match after_key.find(")") {
          Some(close) => {
            let args = after_key.unsafe_substring(start=0, end=close)
            if e2e_split_args(args).length() != nargs {
              return false
            }
            if is_shift && args.contains("&") {
              return false
            }
            if close + 1 < after_key.length() {
              let next = after_key.get_char(close + 1).unwrap()
              if next == '.' {
                return false
              }
            }
            rest = after_key.unsafe_substring(
              start=close + 1,
              end=after_key.length(),
            )
          }
          None => return false
        }
      }
      None => break
    }
  }
  count == expect_count
}

///|
/// E55: S4e 20 命令の生成コード契約の静的検査。
/// - unary/addsub/minmax/mul: 入力対を 2 組使い各演算を 2 回適用するため、
///   各 API 呼び出しが 2 回ずつ・引数個数どおり（1 引数は abs/neg、他は 2 引数）
/// - shift: `@simd.i32x4_shl/shr_s/shr_u` と `@simd.i64x2_shl/shr_s/shr_u` が
///   7 count 分の 7 回現れ、いずれも `&` を含まない（ライブラリ側の
///   `shift & 31` / `shift & 63` に委ねる生成形）
fn e2e_e55_generated_ok(id : String, src : String) -> Bool {
  let calls = e2e_e55_api_calls(id)
  if calls.length() == 0 {
    return true
  }
  let shift_case = id.contains("shift-")
  for entry in calls {
    let (name, nargs) = entry
    let expect_count = if shift_case { 7 } else { 2 }
    if !e2e_e55_calls_ok(src, name, nargs, expect_count) {
      return false
    }
  }
  true
}

///|
/// E56: S4f 各ケースで生成コードに現れるべき `@simd.<api>` 呼び出し
/// （API 名、引数個数、出現回数）。narrow_i16x8 は 2 入力対 × 2 演算で各 2 回、
/// dot は 2 入力対で 2 回、その他は各 1 回。
fn e2e_e56_api_calls(id : String) -> Array[(String, Int32, Int32)] {
  match id {
    "E56-narrow-i8x16" =>
      [("i8x16_narrow_i16x8_s", 2, 1), ("i8x16_narrow_i16x8_u", 2, 1)]
    "E56-narrow-i16x8" =>
      [("i16x8_narrow_i32x4_s", 2, 2), ("i16x8_narrow_i32x4_u", 2, 2)]
    "E56-extend-i16x8" =>
      [
        ("i16x8_extend_low_i8x16_s", 1, 1),
        ("i16x8_extend_high_i8x16_s", 1, 1),
        ("i16x8_extend_low_i8x16_u", 1, 1),
        ("i16x8_extend_high_i8x16_u", 1, 1),
      ]
    "E56-extend-i32x4" =>
      [
        ("i32x4_extend_low_i16x8_s", 1, 1),
        ("i32x4_extend_high_i16x8_s", 1, 1),
        ("i32x4_extend_low_i16x8_u", 1, 1),
        ("i32x4_extend_high_i16x8_u", 1, 1),
      ]
    "E56-extend-i64x2" =>
      [
        ("i64x2_extend_low_i32x4_s", 1, 1),
        ("i64x2_extend_high_i32x4_s", 1, 1),
        ("i64x2_extend_low_i32x4_u", 1, 1),
        ("i64x2_extend_high_i32x4_u", 1, 1),
      ]
    "E56-extmul-i16x8" =>
      [
        ("i16x8_extmul_low_i8x16_s", 2, 1),
        ("i16x8_extmul_high_i8x16_s", 2, 1),
        ("i16x8_extmul_low_i8x16_u", 2, 1),
        ("i16x8_extmul_high_i8x16_u", 2, 1),
      ]
    "E56-extmul-i32x4" =>
      [
        ("i32x4_extmul_low_i16x8_s", 2, 1),
        ("i32x4_extmul_high_i16x8_s", 2, 1),
        ("i32x4_extmul_low_i16x8_u", 2, 1),
        ("i32x4_extmul_high_i16x8_u", 2, 1),
      ]
    "E56-extmul-i64x2" =>
      [
        ("i64x2_extmul_low_i32x4_s", 2, 1),
        ("i64x2_extmul_high_i32x4_s", 2, 1),
        ("i64x2_extmul_low_i32x4_u", 2, 1),
        ("i64x2_extmul_high_i32x4_u", 2, 1),
      ]
    "E56-extadd-i16x8" =>
      [
        ("i16x8_extadd_pairwise_i8x16_s", 1, 1),
        ("i16x8_extadd_pairwise_i8x16_u", 1, 1),
      ]
    "E56-extadd-i32x4" =>
      [
        ("i32x4_extadd_pairwise_i16x8_s", 1, 1),
        ("i32x4_extadd_pairwise_i16x8_u", 1, 1),
      ]
    "E56-dot-i16x8" => [("i32x4_dot_i16x8_s", 2, 2)]
    _ => []
  }
}

///|
/// E56: 生成コード中の `@simd.<name>(...)` を全出現検査する。
/// - 各呼び出しの引数個数が `nargs` に一致する（1 入力/2 入力の取り違え検出）
/// - 出現回数が `expect_count` に一致する
/// - 呼び出し直後に `.` メソッド（`.reinterpret_as_int()` 等の int 化）が
///   付いていない（結果は V128 のまま）
fn e2e_e56_calls_ok(
  src : String,
  name : String,
  nargs : Int32,
  expect_count : Int32,
) -> Bool {
  let key = if name.has_prefix("_w2m_") {
    name + "("
  } else {
    "@simd." + name + "("
  }
  let mut rest = src
  let mut count = 0
  while true {
    match rest.find(key) {
      Some(idx) => {
        count += 1
        let after_key = rest.unsafe_substring(
          start=idx + key.length(),
          end=rest.length(),
        )
        match after_key.find(")") {
          Some(close) => {
            let args = after_key.unsafe_substring(start=0, end=close)
            if e2e_split_args(args).length() != nargs {
              return false
            }
            if close + 1 < after_key.length() {
              let next = after_key.get_char(close + 1).unwrap()
              if next == '.' {
                return false
              }
            }
            rest = after_key.unsafe_substring(
              start=close + 1,
              end=after_key.length(),
            )
          }
          None => return false
        }
      }
      None => break
    }
  }
  count == expect_count
}

///|
/// E56: S4f 33 命令の生成コード契約の静的検査（実 API 名・引数個数・
/// 呼び出し回数・結果を int 化しないこと）。
fn e2e_e56_generated_ok(id : String, src : String) -> Bool {
  let calls = e2e_e56_api_calls(id)
  if calls.length() == 0 {
    return true
  }
  for entry in calls {
    let (name, nargs, expect_count) = entry
    if !e2e_e56_calls_ok(src, name, nargs, expect_count) {
      return false
    }
  }
  true
}

///|
/// E57: `@simd.<name>(` 呼び出しの括弧内引数リストを括弧の入れ子を考慮して
/// 分割する（`f32x4_splat(Float::reinterpret_from_int(1065353216))` の内側の
/// 括弧を引数の終端と誤認しない）。返り値は (引数列, 呼び出しの閉じ括弧位置)。
fn e2e_e57_parse_call_args(after_open : String) -> (Array[String], Int32)? {
  let args : Array[String] = []
  let mut depth = 0
  let mut start = 0
  let mut i = 0
  while i < after_open.length() {
    let c = after_open.get_char(i).unwrap()
    if c == '(' {
      depth += 1
    } else if c == ')' {
      if depth == 0 {
        args.push(
          @common.trim_ascii(after_open.unsafe_substring(start~, end=i)),
        )
        return Some((args, i))
      }
      depth -= 1
    } else if c == ',' && depth == 0 {
      args.push(@common.trim_ascii(after_open.unsafe_substring(start~, end=i)))
      start = i + 1
    }
    i += 1
  }
  None
}

///|
/// E57: 生成コード中の `@simd.<name>(...)` 全呼び出しの引数リストを出現順で
/// 返す。
fn e2e_e57_call_args(src : String, name : String) -> Array[Array[String]] {
  let key = if name.has_prefix("_w2m_") {
    name + "("
  } else {
    "@simd." + name + "("
  }
  let out : Array[Array[String]] = []
  let mut rest = src
  while true {
    match rest.find(key) {
      Some(idx) => {
        let after = rest.unsafe_substring(
          start=idx + key.length(),
          end=rest.length(),
        )
        match e2e_e57_parse_call_args(after) {
          Some((args, close)) => {
            out.push(args)
            rest = after.unsafe_substring(start=close + 1, end=after.length())
          }
          None => break
        }
      }
      None => break
    }
  }
  out
}

///|
/// E57: 生成コード中の `@simd.<name>(...)` を全出現検査する。
/// - 各呼び出しの引数個数が `nargs` に一致する（入れ子括弧を考慮）
/// - 出現回数が `expect_count` に一致する
/// - 呼び出し直後に `.` メソッド（`.reinterpret_as_int()` 等の型変換）が
///   付いていない（V128 は V128 のまま、extract は Float/Double のまま）
fn e2e_e57_calls_ok(
  src : String,
  name : String,
  nargs : Int32,
  expect_count : Int32,
) -> Bool {
  let key = if name.has_prefix("_w2m_") {
    name + "("
  } else {
    "@simd." + name + "("
  }
  let mut rest = src
  let mut count = 0
  while true {
    match rest.find(key) {
      Some(idx) => {
        count += 1
        let after = rest.unsafe_substring(
          start=idx + key.length(),
          end=rest.length(),
        )
        match e2e_e57_parse_call_args(after) {
          Some((args, close)) => {
            if args.length() != nargs {
              return false
            }
            if close + 1 < after.length() {
              let next = after.get_char(close + 1).unwrap()
              if next == '.' {
                return false
              }
            }
            rest = after.unsafe_substring(start=close + 1, end=after.length())
          }
          None => return false
        }
      }
      None => break
    }
  }
  count == expect_count
}

///|
/// E57: 各ケースで生成コードに現れるべき `@simd.<api>` 呼び出し
/// （API 名、引数個数、出現回数）。fold が全 lane を extract_lane で
/// 取り出すため、extract_lane の回数は「畳み込んだ lane 総数」になる。
fn e2e_e57_api_calls(id : String) -> Array[(String, Int32, Int32)] {
  match id {
    "E57-splat-lane-f32x4" =>
      [
        ("f32x4_splat", 1, 6),
        ("f32x4_extract_lane", 2, 45),
        ("f32x4_replace_lane", 3, 4),
      ]
    "E57-splat-lane-f64x2" =>
      [
        ("f64x2_splat", 1, 6),
        ("f64x2_extract_lane", 2, 25),
        ("f64x2_replace_lane", 3, 4),
      ]
    "E57-arith-f32x4" =>
      [
        ("f32x4_abs", 1, 2),
        ("_w2m_neg_f32x4", 1, 3),
        ("f32x4_sqrt", 1, 2),
        ("f32x4_add", 2, 3),
        ("f32x4_sub", 2, 3),
        ("f32x4_mul", 2, 3),
        ("f32x4_div", 2, 3),
        ("f32x4_extract_lane", 2, 72),
      ]
    "E57-arith-f64x2" =>
      [
        ("f64x2_abs", 1, 4),
        ("_w2m_neg_f64x2", 1, 5),
        ("f64x2_sqrt", 1, 4),
        ("f64x2_add", 2, 6),
        ("f64x2_sub", 2, 6),
        ("f64x2_mul", 2, 6),
        ("f64x2_div", 2, 6),
        ("f64x2_extract_lane", 2, 72),
      ]
    "E57-minmax-f32x4" =>
      [("f32x4_min", 2, 3), ("f32x4_max", 2, 3), ("f32x4_extract_lane", 2, 48)]
    "E57-minmax-f64x2" =>
      [("f64x2_min", 2, 4), ("f64x2_max", 2, 4), ("f64x2_extract_lane", 2, 32)]
    "E57-rounding-f32x4" =>
      [
        ("f32x4_ceil", 1, 5),
        ("f32x4_floor", 1, 5),
        ("f32x4_trunc", 1, 5),
        ("f32x4_nearest", 1, 5),
        ("f32x4_extract_lane", 2, 80),
      ]
    "E57-rounding-f64x2" =>
      [
        ("f64x2_ceil", 1, 9),
        ("f64x2_floor", 1, 9),
        ("f64x2_trunc", 1, 9),
        ("f64x2_nearest", 1, 9),
        ("f64x2_extract_lane", 2, 72),
      ]
    _ => []
  }
}

///|
/// E57: `extract_lane` 呼び出し全体で、第 2 引数（lane 即値）の出現回数が
/// lane ごとに `expected` と一致することを確認する（即値の取り違え・欠落の
/// 検出）。`expected[i]` は lane i の出現回数。
fn e2e_e57_lane_distribution_ok(
  src : String,
  api : String,
  expected : Array[Int32],
) -> Bool {
  let args_all = e2e_e57_call_args(src, api)
  let mut total = 0
  for i, want in expected {
    let target = i.to_string()
    let mut got = 0
    for args in args_all {
      if args.length() >= 2 && args[1] == target {
        got += 1
      }
    }
    if got != want {
      return false
    }
    total += want
  }
  total == args_all.length()
}

///|
/// E57: `replace_lane` の生成コードが実 API の `(v, x, lane)` 引数順であること
/// （第 0 引数が V128 変数、第 1 引数が f32/f64 式 `scalar_marker`、第 3 引数が
/// lane 即値）と、lane 即値の出現順が `expected_lanes` と一致することを確認する。
fn e2e_e57_replace_lane_order_ok(
  src : String,
  api : String,
  expected_lanes : Array[String],
  scalar_marker : String,
) -> Bool {
  let args_all = e2e_e57_call_args(src, api)
  if args_all.length() != expected_lanes.length() {
    return false
  }
  for i, args in args_all {
    if args.length() != 3 {
      return false
    }
    if args[2] != expected_lanes[i] {
      return false
    }
    if !args[0].has_prefix("v_") {
      return false
    }
    // スカラー引数は変数（lower が f32/f64 定数を let で外出しする）か、
    // 直接の f32/f64 ビット復元式のどちらか。lane 即値が第 2 引数に来ない
    // ことは `args[2] == expected_lanes[i]` で固定する。
    if !(args[1].has_prefix("v_") || args[1].contains(scalar_marker)) {
      return false
    }
  }
  true
}

///|
/// E57: `splat` の生成コードが 1 引数で、定数 splat の引数が f32/f64 の
/// ビット復元式（`scalar_marker`）を持つこと。`count - 1` 回が定数、残り 1 回は
/// extract → splat の往復（変数）になる。
fn e2e_e57_splat_args_ok(
  src : String,
  api : String,
  scalar_marker : String,
  count : Int32,
) -> Bool {
  let args_all = e2e_e57_call_args(src, api)
  if args_all.length() != count {
    return false
  }
  let mut literals = 0
  for args in args_all {
    if args.length() != 1 {
      return false
    }
    if args[0].has_prefix("v_") || args[0].contains(scalar_marker) {
      literals += 1
    }
  }
  // 生成コード全体に f32/f64 のビット復元リテラルが現れること。
  literals == count && src.contains(scalar_marker)
}

///|
/// E57: S5a 36 命令の生成コード契約の静的検査（実 API 名・引数個数・呼び出し
/// 回数・引数順・lane 即値分布）。
fn e2e_e57_generated_ok(id : String, src : String) -> Bool {
  let calls = e2e_e57_api_calls(id)
  if calls.length() == 0 {
    return true
  }
  for entry in calls {
    let (name, nargs, expect_count) = entry
    if !e2e_e57_calls_ok(src, name, nargs, expect_count) {
      return false
    }
  }
  if id == "E57-splat-lane-f32x4" {
    // fold 10 回 × 4 lane + 明示 extract 4 + 往復 extract 1 = 45 回。
    // 内訳: lane0=11, lane1=12（往復分 +1）, lane2=11, lane3=11。
    if !e2e_e57_lane_distribution_ok(src, "f32x4_extract_lane", [11, 12, 11, 11]) {
      return false
    }
    if !e2e_e57_replace_lane_order_ok(
        src,
        "f32x4_replace_lane",
        ["0", "1", "2", "3"],
        "Float::reinterpret_from_int(",
      ) {
      return false
    }
    if !e2e_e57_splat_args_ok(
        src, "f32x4_splat", "Float::reinterpret_from_int(", 6,
      ) {
      return false
    }
  } else if id == "E57-splat-lane-f64x2" {
    // fold 10 回 × 2 lane + 明示 extract 4 + 往復 extract 1 = 25 回。
    // 内訳: lane0=12, lane1=13（往復分 +1）。
    if !e2e_e57_lane_distribution_ok(src, "f64x2_extract_lane", [12, 13]) {
      return false
    }
    if !e2e_e57_replace_lane_order_ok(
        src,
        "f64x2_replace_lane",
        ["0", "1", "0", "1"],
        "reinterpret_as_double()",
      ) {
      return false
    }
    if !e2e_e57_splat_args_ok(src, "f64x2_splat", "reinterpret_as_double()", 6) {
      return false
    }
  }
  true
}

///|
/// E58: 各ケースで生成コードに現れるべき `@simd.<api>` 呼び出し
/// （API 名、引数個数、出現回数）。比較は 2 引数、変換は 1 引数。
/// 比較/変換の結果はすべて使用してチェックサムへ畳むため、呼び出し回数は
/// 入力ベクタ数 × 演算子数になる。extract_lane は畳む lane 総数（i32x4 は
/// マスク/整数結果の全 4 lane、f32x4/f64x2 は浮動小数点結果の全 lane）。
fn e2e_e58_api_calls(id : String) -> Array[(String, Int32, Int32)] {
  match id {
    "E58-cmp-f32x4" =>
      [
        ("f32x4_eq", 2, 4),
        ("f32x4_ne", 2, 4),
        ("f32x4_lt", 2, 4),
        ("f32x4_gt", 2, 4),
        ("f32x4_le", 2, 4),
        ("f32x4_ge", 2, 4),
        ("i32x4_extract_lane", 2, 96),
      ]
    "E58-cmp-f64x2" =>
      [
        ("f64x2_eq", 2, 7),
        ("f64x2_ne", 2, 7),
        ("f64x2_lt", 2, 7),
        ("f64x2_gt", 2, 7),
        ("f64x2_le", 2, 7),
        ("f64x2_ge", 2, 7),
        ("i32x4_extract_lane", 2, 168),
      ]
    "E58-demote-f64x2" =>
      [("f32x4_demote_f64x2_zero", 1, 10), ("f32x4_extract_lane", 2, 40)]
    "E58-promote-f32x4" =>
      [("f64x2_promote_low_f32x4", 1, 8), ("f64x2_extract_lane", 2, 16)]
    "E58-convert-f32x4" =>
      [
        ("f32x4_convert_i32x4_s", 1, 4),
        ("f32x4_convert_i32x4_u", 1, 4),
        ("f32x4_extract_lane", 2, 32),
      ]
    "E58-convert-f64x2" =>
      [
        ("f64x2_convert_low_i32x4_s", 1, 4),
        ("f64x2_convert_low_i32x4_u", 1, 4),
        ("f64x2_extract_lane", 2, 16),
      ]
    "E58-trunc-sat-f32x4" =>
      [
        ("i32x4_splat", 1, 12),
        ("v128_xor", 2, 12),
        ("i32x4_trunc_sat_f32x4_s", 1, 6),
        ("i32x4_trunc_sat_f32x4_u", 1, 6),
        ("i32x4_extract_lane", 2, 48),
      ]
    "E58-trunc-sat-f64x2" =>
      [
        ("i32x4_splat", 1, 20),
        ("v128_xor", 2, 20),
        ("i32x4_trunc_sat_f64x2_s_zero", 1, 10),
        ("i32x4_trunc_sat_f64x2_u_zero", 1, 10),
        ("i32x4_extract_lane", 2, 80),
      ]
    _ => []
  }
}

///|
/// E58: 生成コード中の `@simd.<name>(...)` の呼び出し回数と各引数個数を検査する
/// （extract_lane は直後に `.reinterpret_as_int()` 等が付くため、`.` の有無は
/// 見ない）。比較・変換 API は `e2e_e57_calls_ok` で `.` 禁止も合わせて検査する。
fn e2e_e58_extract_calls_ok(
  src : String,
  name : String,
  nargs : Int32,
  expect_count : Int32,
) -> Bool {
  let args_all = e2e_e57_call_args(src, name)
  if args_all.length() != expect_count {
    return false
  }
  for args in args_all {
    if args.length() != nargs {
      return false
    }
  }
  true
}

///|
/// E58: S5b 22 命令の生成コード契約の静的検査（実 API 名・引数個数・呼び出し
/// 回数・比較/変換結果を V128 のまま int 化しないこと）。
fn e2e_e58_generated_ok(id : String, src : String) -> Bool {
  let calls = e2e_e58_api_calls(id)
  if calls.length() == 0 {
    return true
  }
  for entry in calls {
    let (name, nargs, expect_count) = entry
    let is_extract = name == "i32x4_extract_lane" ||
      name == "f32x4_extract_lane" ||
      name == "f64x2_extract_lane"
    if is_extract {
      if !e2e_e58_extract_calls_ok(src, name, nargs, expect_count) {
        return false
      }
    } else if !e2e_e57_calls_ok(src, name, nargs, expect_count) {
      return false
    }
  }
  true
}

///|
/// E58: `e2e_e58_generated_ok` の自己検査用に、各 API を期待回数だけ正しい
/// 引数個数で呼ぶ合成ソースを作る（`skip_api` に一致する API は省く）。
fn e2e_e58_synth_src(id : String, skip_api : String) -> String {
  let sb = StringBuilder()
  for entry in e2e_e58_api_calls(id) {
    let (name, nargs, count) = entry
    if name != skip_api {
      for _i = 0; _i < count; _i = _i + 1 {
        sb.write_string("@simd." + name + "(")
        for k = 0; k < nargs; k = k + 1 {
          if k > 0 {
            sb.write_string(", ")
          }
          sb.write_string("v_" + k.to_string())
        }
        sb.write_string(")\n")
      }
    }
  }
  sb.to_string()
}

///|
/// 生成ファイル列から suffix 一致の内容を取り出す。無ければ空文字列
/// （E59 の契約検査は空文字列を不合格として扱う）。
fn e2e_generated_or_empty(
  files : Array[@w2m.GeneratedFile],
  suffix : String,
) -> String {
  match e2e_find_generated(files, suffix) {
    Some(s) => s
    None => ""
  }
}

///|
/// E59: Phase 7-global の生成コード契約の静的検査。引数は生成ファイルから
/// 取り出した chunk_000/funcs.mbt・boot/register.mbt・chunk_000/moon.pkg・
/// boot/module.mbt。global の読み書き順序、未使用 get の DCE、f32/f64 の
/// ビット保持初期化、v128 の `@simd.i32x4_const` 初期化と `@simd` import、
/// global export を確認する。
fn e2e_e59_generated_ok(
  id : String,
  funcs : String,
  boot : String,
  chunk_pkg : String,
  module_src : String,
) -> Bool {
  let simd_marker = "\"moonbitlang/core/simd\" @simd"
  if id == "E59-scalar-const-get" {
    funcs.contains("let v_0 = rt.g_0") &&
    funcs.contains("let v_4 = rt.g_1") &&
    funcs.contains("let v_8 = rt.g_2") &&
    funcs.contains("let v_13 = rt.g_3") &&
    !chunk_pkg.contains(simd_marker)
  } else if id == "E59-scalar-set-order" {
    // 未使用 get（g4）は lower の DCE で消え、set は 4 型とも残る。
    !funcs.contains("rt.g_4") &&
    funcs.contains("  rt.g_0 = v_3\n") &&
    funcs.contains("  rt.g_1 = v_10\n") &&
    funcs.contains("  rt.g_2 = v_24\n") &&
    funcs.contains("  rt.g_3 = v_30\n") &&
    boot.contains("  rt.g_0 = 10\n") &&
    boot.contains("  rt.g_1 = -3L\n") &&
    boot.contains("  rt.g_2 = Float::reinterpret_from_int(1069547520)\n") &&
    boot.contains(
      "  rt.g_3 = (-4610560118520545280L).reinterpret_as_double()\n",
    ) &&
    boot.contains("  rt.g_4 = 99\n")
  } else if id == "E59-scalar-bits" {
    boot.contains("  rt.g_0 = Float::reinterpret_from_int(2143363909)\n") &&
    boot.contains("  rt.g_1 = (9221120237041095220L).reinterpret_as_double()\n") &&
    boot.contains("  rt.g_2 = Float::reinterpret_from_int(-2147483648)\n") &&
    boot.contains(
      "  rt.g_3 = (-9223372036854775808L).reinterpret_as_double()\n",
    ) &&
    funcs.contains("Float::reinterpret_from_int(2143289635)") &&
    funcs.contains("(1L).reinterpret_as_double()")
  } else if id == "E59-v128-get-simd" {
    chunk_pkg.contains(simd_marker) &&
    boot.contains(
      "  rt.g_0 = @simd.i32x4_const(0x01020304, 0x00000010, 0x7fffffff, 0x80000000)\n",
    ) &&
    boot.contains(
      "  rt.g_1 = @simd.i32x4_const(0x00000001, 0xffffffff, 0x00000002, 0x00000003)\n",
    ) &&
    boot.contains(
      "  rt.g_2 = @simd.i32x4_const(0x11111111, 0x22222222, 0x33333333, 0x44444444)\n",
    ) &&
    funcs.contains("@simd.i32x4_add(") &&
    funcs.contains("@simd.i32x4_mul(")
  } else if id == "E59-v128-set-roundtrip" {
    chunk_pkg.contains(simd_marker) &&
    boot.contains(
      "  rt.g_0 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n",
    ) &&
    boot.contains(
      "  rt.g_1 = @simd.i32x4_const(0x00000005, 0x00000006, 0x00000007, 0x00000008)\n",
    ) &&
    boot.contains(
      "  rt.g_2 = @simd.i32x4_const(0x00010000, 0x00020000, 0x00030000, 0x00040000)\n",
    ) &&
    funcs.contains("  rt.g_0 = v_4\n") &&
    funcs.contains("  rt.g_1 = v_7\n") &&
    funcs.contains("  rt.g_0 = v_10\n") &&
    funcs.contains("@simd.v128_xor(") &&
    module_src.contains(
      "pub fn Module::g(self : Module) -> V128 {\n  self.rt.g_0\n}\n",
    )
  } else if id == "E59-v128-dce-order" {
    chunk_pkg.contains(simd_marker) &&
    !funcs.contains("rt.g_1") &&
    boot.contains(
      "  rt.g_1 = @simd.i32x4_const(0xdeadbeef, 0x00000001, 0x00000002, 0x00000003)\n",
    ) &&
    funcs.contains(
      "  let v_3 = @simd.i32x4_const(0x00000009, 0x00000009, 0x00000009, 0x00000009)\n" +
      "  rt.g_0 = v_3\n" +
      "  let v_4 = @simd.i32x4_const(0x00000008, 0x00000008, 0x00000008, 0x00000008)\n" +
      "  rt.g_0 = v_4\n" +
      "  let v_5 = rt.g_0\n",
    )
  } else {
    true
  }
}

///|
/// S6b: 生成コード中の部分文字列 `needle` の非重複出現回数。
fn e2e_s6b_count(src : String, needle : String) -> Int32 {
  if needle.length() == 0 {
    return 0
  }
  let mut rest = src
  let mut n = 0
  while true {
    match rest.find(needle) {
      Some(idx) => {
        n += 1
        rest = rest.unsafe_substring(
          start=idx + needle.length(),
          end=rest.length(),
        )
      }
      None => break
    }
  }
  n
}

///|
/// S6b: `@simd.<api>(` の全出現が `_w2m_quiet_<shape>(@simd.<api>(` の形で
/// 直前に包まれていること、かつ出現回数が `expect_count` に一致することを確認する。
fn e2e_s6b_wrap_ok(
  src : String,
  api : String,
  helper : String,
  expect_count : Int32,
) -> Bool {
  let key = "@simd." + api + "("
  let wrap = helper + "("
  let mut rest = src
  let mut count = 0
  while true {
    match rest.find(key) {
      Some(idx) => {
        count += 1
        if idx < wrap.length() {
          return false
        }
        if rest.unsafe_substring(start=idx - wrap.length(), end=idx) != wrap {
          return false
        }
        rest = rest.unsafe_substring(
          start=idx + key.length(),
          end=rest.length(),
        )
      }
      None => break
    }
  }
  count == expect_count
}

///|
/// S6b: `@simd.<api>(` が quieting ヘルパで包まれておらず、出現回数が
/// `expect_count` に一致することを確認する。pmin/pmax は比較 + bitselect
/// ヘルパ（`_w2m_pmin_*` / `_w2m_pmax_*`）へ lower されるため、E57/E60 の
/// 期待生成コードでは `@simd.f32x4_pmin` 等の出現回数は 0 になる。
fn e2e_s6b_unwrapped_ok(
  src : String,
  api : String,
  expect_count : Int32,
) -> Bool {
  !src.contains("_w2m_quiet_f32x4(@simd." + api + "(") &&
  !src.contains("_w2m_quiet_f64x2(@simd." + api + "(") &&
  e2e_s6b_count(src, "@simd." + api + "(") == expect_count
}

///|
/// S6b: quieting ヘルパの定義数・呼び出し数・利用形を確認する。定義は
/// `fn _w2m_quiet_<shape>(`、呼び出しは `_w2m_quiet_<shape>(@simd.` の形だけを
/// 許し、定義数が `expect_defs`（0/1）、呼び出し数が `expect_calls` に一致し、
/// 二重ラップ等の余分な出現が無いこと（全出現 = 定義 + 呼び出し）を確認する。
fn e2e_s6b_helper_ok(
  src : String,
  helper : String,
  expect_defs : Int32,
  expect_calls : Int32,
) -> Bool {
  let defs = e2e_s6b_count(src, "fn " + helper + "(")
  let wrapped = e2e_s6b_count(src, helper + "(@simd.")
  let total = e2e_s6b_count(src, helper + "(")
  defs == expect_defs && wrapped == expect_calls && total == defs + wrapped
}

///|
/// S6b: pmin/pmax ヘルパのような通常の関数呼び出しの定義数と（2 引数呼び出しを
/// 含む）出現回数を確認する。定義は `fn <name>(`、呼び出しは `<name>(` で、定義以外の
/// 全出現を呼び出しと数える。
fn e2e_s6b_fn_ok(
  src : String,
  name : String,
  expect_defs : Int32,
  expect_calls : Int32,
) -> Bool {
  let defs = e2e_s6b_count(src, "fn " + name + "(")
  let total = e2e_s6b_count(src, name + "(")
  defs == expect_defs && total - defs == expect_calls
}

///|
/// S6b: quieting ヘルパ定義の本体が quiet bit 定数（f32: 0x00400000、
/// f64: 0x0008000000000000）と `@simd.v128_or_(` を含むことを確認する。
fn e2e_s6b_helper_body_ok(
  src : String,
  helper : String,
  quiet_const : String,
) -> Bool {
  let decl = "fn " + helper + "(v : V128) -> V128 {"
  match src.find(decl) {
    Some(start) => {
      let tail = src.unsafe_substring(
        start=start + decl.length(),
        end=src.length(),
      )
      let end = match tail.find("///|\n") {
        Some(rel) => rel
        None => tail.length()
      }
      let body = tail.unsafe_substring(start=0, end~)
      body.contains("@simd.v128_or_(") && body.contains(quiet_const)
    }
    None => false
  }
}

///|
/// S6b: pmin/pmax ヘルパ定義の本体が「比較 + bitselect」であることを確認する。
/// `cmp_api` は `f32x4_lt` / `f32x4_gt` / `f64x2_lt` / `f64x2_gt`。NaN 比較は
/// 偽なので第 1 オペランド a が選ばれ、sNaN ビットを quiet 化せず保持する。
/// 本体に quieting 用の `@simd.v128_or_(` が無いことも確認する。
fn e2e_s6b_pmin_body_ok(
  src : String,
  helper : String,
  cmp_api : String,
) -> Bool {
  let decl = "fn " + helper + "(a : V128, b : V128) -> V128 {"
  match src.find(decl) {
    Some(start) => {
      let tail = src.unsafe_substring(
        start=start + decl.length(),
        end=src.length(),
      )
      let end = match tail.find("///|\n") {
        Some(rel) => rel
        None => tail.length()
      }
      let body = tail.unsafe_substring(start=0, end~)
      body.contains("@simd." + cmp_api + "(b, a)") &&
      body.contains("@simd.v128_bitselect(b, a, m)") &&
      !body.contains("@simd.v128_or_(")
    }
    None => false
  }
}

///|
/// S6b: chunk 先頭（最初の `pub fn` より前）に期待するヘルパ定義だけが、指定の
/// 固定順（shape ごとに quiet → neg → pmin → pmax）で 1 個ずつ `///|` 区切り付きで
/// 置かれていることを確認する。`helpers` に無いヘルパ定義（重複含む）は不合格。
fn e2e_s6b_helper_defs_ok(src : String, helpers : Array[String]) -> Bool {
  let mut last = -1
  for h in helpers {
    let decl = "///|\nfn " + h + "("
    match src.find(decl) {
      Some(pos) => if pos <= last { return false } else { last = pos }
      None => return false
    }
  }
  if e2e_s6b_count(src, "fn _w2m_") != helpers.length() {
    return false
  }
  match src.find("pub fn ") {
    Some(fpos) => last < fpos
    None => true
  }
}

///|
/// S6b: signaling NaN quieting の生成コード契約の静的検査。
/// 対象 12 演算（f32x4/f64x2 の min/max・ceil/floor/trunc/nearest）は
/// `_w2m_quiet_f32x4(` / `_w2m_quiet_f64x2(` で包まれ、chunk 先頭にヘルパ定義が
/// shape ごとに 1 個だけ生成される。pmin/pmax は quieting で包まず、比較 +
/// bitselect の `_w2m_pmin_*` / `_w2m_pmax_*` ヘルパへ lower され、chunk 先頭では
/// shape ごとに quiet → neg → pmin → pmax の順に並ぶ（`@simd.f32x4_pmin` 等は生成
/// されない）。ヘルパを必要としない既存 E57（splat-lane・arith）ケースには
/// ヘルパが生成されない。
fn e2e_s6b_generated_ok(
  id : String,
  funcs : String,
  chunk_pkg : String,
) -> Bool {
  let simd_marker = "\"moonbitlang/core/simd\" @simd"
  let h32 = "_w2m_quiet_f32x4"
  let h64 = "_w2m_quiet_f64x2"
  let pmin32 = "_w2m_pmin_f32x4"
  let pmax32 = "_w2m_pmax_f32x4"
  let pmin64 = "_w2m_pmin_f64x2"
  let pmax64 = "_w2m_pmax_f64x2"
  match id {
    "E57-splat-lane-f32x4" | "E57-splat-lane-f64x2" => !funcs.contains("_w2m_")
    "E57-arith-f32x4" | "E57-arith-f64x2" =>
      !funcs.contains("_w2m_quiet") &&
      !funcs.contains("_w2m_pmin") &&
      !funcs.contains("_w2m_pmax")
    "E57-minmax-f32x4" =>
      chunk_pkg.contains(simd_marker) &&
      e2e_s6b_helper_defs_ok(funcs, [h32, pmin32, pmax32]) &&
      e2e_s6b_helper_ok(funcs, h32, 1, 6) &&
      e2e_s6b_helper_body_ok(funcs, h32, "0x00400000") &&
      e2e_s6b_fn_ok(funcs, pmin32, 1, 3) &&
      e2e_s6b_fn_ok(funcs, pmax32, 1, 3) &&
      e2e_s6b_pmin_body_ok(funcs, pmin32, "f32x4_lt") &&
      e2e_s6b_pmin_body_ok(funcs, pmax32, "f32x4_gt") &&
      e2e_s6b_wrap_ok(funcs, "f32x4_min", h32, 3) &&
      e2e_s6b_wrap_ok(funcs, "f32x4_max", h32, 3) &&
      e2e_s6b_unwrapped_ok(funcs, "f32x4_pmin", 0) &&
      e2e_s6b_unwrapped_ok(funcs, "f32x4_pmax", 0)
    "E57-minmax-f64x2" =>
      chunk_pkg.contains(simd_marker) &&
      e2e_s6b_helper_defs_ok(funcs, [h64, pmin64, pmax64]) &&
      e2e_s6b_helper_ok(funcs, h64, 1, 8) &&
      e2e_s6b_helper_body_ok(funcs, h64, "0x0008000000000000") &&
      e2e_s6b_fn_ok(funcs, pmin64, 1, 4) &&
      e2e_s6b_fn_ok(funcs, pmax64, 1, 4) &&
      e2e_s6b_pmin_body_ok(funcs, pmin64, "f64x2_lt") &&
      e2e_s6b_pmin_body_ok(funcs, pmax64, "f64x2_gt") &&
      e2e_s6b_wrap_ok(funcs, "f64x2_min", h64, 4) &&
      e2e_s6b_wrap_ok(funcs, "f64x2_max", h64, 4) &&
      e2e_s6b_unwrapped_ok(funcs, "f64x2_pmin", 0) &&
      e2e_s6b_unwrapped_ok(funcs, "f64x2_pmax", 0)
    "E57-rounding-f32x4" =>
      chunk_pkg.contains(simd_marker) &&
      e2e_s6b_helper_defs_ok(funcs, [h32]) &&
      e2e_s6b_helper_ok(funcs, h32, 1, 20) &&
      e2e_s6b_helper_body_ok(funcs, h32, "0x00400000") &&
      e2e_s6b_wrap_ok(funcs, "f32x4_ceil", h32, 5) &&
      e2e_s6b_wrap_ok(funcs, "f32x4_floor", h32, 5) &&
      e2e_s6b_wrap_ok(funcs, "f32x4_trunc", h32, 5) &&
      e2e_s6b_wrap_ok(funcs, "f32x4_nearest", h32, 5)
    "E57-rounding-f64x2" =>
      chunk_pkg.contains(simd_marker) &&
      e2e_s6b_helper_defs_ok(funcs, [h64]) &&
      e2e_s6b_helper_ok(funcs, h64, 1, 36) &&
      e2e_s6b_helper_body_ok(funcs, h64, "0x0008000000000000") &&
      e2e_s6b_wrap_ok(funcs, "f64x2_ceil", h64, 9) &&
      e2e_s6b_wrap_ok(funcs, "f64x2_floor", h64, 9) &&
      e2e_s6b_wrap_ok(funcs, "f64x2_trunc", h64, 9) &&
      e2e_s6b_wrap_ok(funcs, "f64x2_nearest", h64, 9)
    "E60-quiet-f32x4" =>
      chunk_pkg.contains(simd_marker) &&
      e2e_s6b_helper_defs_ok(funcs, [h32]) &&
      e2e_s6b_helper_ok(funcs, h32, 1, 32) &&
      e2e_s6b_helper_body_ok(funcs, h32, "0x00400000") &&
      e2e_s6b_wrap_ok(funcs, "f32x4_min", h32, 4) &&
      e2e_s6b_wrap_ok(funcs, "f32x4_max", h32, 4) &&
      e2e_s6b_wrap_ok(funcs, "f32x4_ceil", h32, 6) &&
      e2e_s6b_wrap_ok(funcs, "f32x4_floor", h32, 6) &&
      e2e_s6b_wrap_ok(funcs, "f32x4_trunc", h32, 6) &&
      e2e_s6b_wrap_ok(funcs, "f32x4_nearest", h32, 6)
    "E60-quiet-f64x2" =>
      chunk_pkg.contains(simd_marker) &&
      e2e_s6b_helper_defs_ok(funcs, [h64]) &&
      e2e_s6b_helper_ok(funcs, h64, 1, 54) &&
      e2e_s6b_helper_body_ok(funcs, h64, "0x0008000000000000") &&
      e2e_s6b_wrap_ok(funcs, "f64x2_min", h64, 5) &&
      e2e_s6b_wrap_ok(funcs, "f64x2_max", h64, 5) &&
      e2e_s6b_wrap_ok(funcs, "f64x2_ceil", h64, 11) &&
      e2e_s6b_wrap_ok(funcs, "f64x2_floor", h64, 11) &&
      e2e_s6b_wrap_ok(funcs, "f64x2_trunc", h64, 11) &&
      e2e_s6b_wrap_ok(funcs, "f64x2_nearest", h64, 11)
    "E60-pminpmax-f32x4" =>
      chunk_pkg.contains(simd_marker) &&
      e2e_s6b_helper_defs_ok(funcs, [pmin32, pmax32]) &&
      !funcs.contains("_w2m_quiet_") &&
      e2e_s6b_fn_ok(funcs, pmin32, 1, 5) &&
      e2e_s6b_fn_ok(funcs, pmax32, 1, 5) &&
      e2e_s6b_pmin_body_ok(funcs, pmin32, "f32x4_lt") &&
      e2e_s6b_pmin_body_ok(funcs, pmax32, "f32x4_gt") &&
      e2e_s6b_unwrapped_ok(funcs, "f32x4_pmin", 0) &&
      e2e_s6b_unwrapped_ok(funcs, "f32x4_pmax", 0)
    "E60-pminpmax-f64x2" =>
      chunk_pkg.contains(simd_marker) &&
      e2e_s6b_helper_defs_ok(funcs, [pmin64, pmax64]) &&
      !funcs.contains("_w2m_quiet_") &&
      e2e_s6b_fn_ok(funcs, pmin64, 1, 5) &&
      e2e_s6b_fn_ok(funcs, pmax64, 1, 5) &&
      e2e_s6b_pmin_body_ok(funcs, pmin64, "f64x2_lt") &&
      e2e_s6b_pmin_body_ok(funcs, pmax64, "f64x2_gt") &&
      e2e_s6b_unwrapped_ok(funcs, "f64x2_pmin", 0) &&
      e2e_s6b_unwrapped_ok(funcs, "f64x2_pmax", 0)
    _ => true
  }
}

///|
/// E61: 文字列 `needle` の出現回数（重なりなし）。
fn e2e_count_occ(src : String, needle : String) -> Int32 {
  if needle.length() == 0 {
    return 0
  }
  let mut count = 0
  let mut rest = src
  while true {
    match rest.find(needle) {
      Some(i) => {
        count += 1
        let next = i + needle.length()
        if next >= rest.length() {
          break
        }
        rest = rest.unsafe_substring(start=next, end=rest.length())
      }
      None => break
    }
  }
  count
}

///|
/// E61: 各ケースで生成される直接呼び出しの `f_<func_idx>(rt, ...` パターンと
/// 期待回数。Phase 12 (P10-5) 以降、同一 chunk の非 override 定義関数は
/// `(rt.fn_sig_<sig_id>[<slot>])(rt` ではなく直接 `f_<func_idx>(rt, args...)`
/// へ lower される（cross-chunk / imported / override 対象だけが fn_sig 経由）。
/// 関数 index は E61 fixture の関数順（callee が先、caller が最後）。
fn e2e_e61_call_patterns(id : String) -> Array[(String, Int32)] {
  match id {
    "E61-call-scalar-types" =>
      [("f_0(rt,", 1), ("f_1(rt,", 1), ("f_2(rt,", 1), ("f_3(rt,", 1)]
    "E61-call-void-order" => [("f_0(rt,", 2), ("f_1(rt,", 2)]
    "E61-call-global-mem" => [("f_0(rt,", 2)]
    "E61-call-recursion" => [("f_0(rt,", 2), ("f_1(rt,", 2), ("f_2(rt,", 2)]
    "E61-call-arg-order" => [("f_0(rt,", 1)]
    "E61-call-unused-result" => [("f_0(rt,", 2)]
    "E61-call-trap-unreachable" => [("f_0(rt,", 1), ("f_1(rt,", 1)]
    "E61-call-trap-oob" => [("f_0(rt,", 1)]
    "E61-call-v128" => [("f_0(rt,", 1), ("f_1(rt,", 1)]
    _ => []
  }
}

///|
/// E61: Phase 7-call / Phase 12 (P10-5) の生成コード契約の静的検査。
/// - 同一 chunk の非 override 定義関数への直接呼び出しが
///   `f_<func_idx>(rt, args...)` で lower される（呼び出し回数と callee index の
///   一致。同一 chunk なので `rt.fn_sig_` 経由の呼び出しは 0 個）
/// - 0 結果の呼び出しは `let` 束縛せず式文として残る
/// - 未使用結果の呼び出しは `let _ = f_N(rt, ...)` で副作用ごと残る
/// - 引数は左から右の順で渡る（2 引数以上の呼び出しの引数個数を検査）
fn e2e_e61_generated_ok(id : String, src : String) -> Bool {
  let patterns = e2e_e61_call_patterns(id)
  if patterns.length() == 0 {
    return true
  }
  for entry in patterns {
    let (needle, expected) = entry
    if e2e_count_occ(src, needle) != expected {
      return false
    }
  }
  if e2e_count_occ(src, "(rt.fn_sig_") != 0 {
    return false
  }
  if id == "E61-call-void-order" {
    // 0 結果: `let ... = f_0(rt, ...)` の形では出ず、式文になる。
    !src.contains("= f_0(rt,") &&
    !src.contains("= f_1(rt,") &&
    src.contains("\n  f_0(rt,") &&
    src.contains("\n  f_1(rt,")
  } else if id == "E61-call-unused-result" {
    e2e_count_occ(src, "let _ = f_0(rt,") == 2
  } else if id == "E61-call-arg-order" {
    // 引数は評価順（左から右）に渡る: arg1 = v_3（g = x+1 の結果）、
    // arg2 = v_6（g = x+2 の結果）。逆順・欠落は不合格。
    src.contains("= f_0(rt, v_3, v_6)\n")
  } else {
    true
  }
}

///|
/// E62: 文字列 `needle` の出現回数（重なりなし）。
fn e2e_e62_count(src : String, needle : String) -> Int32 {
  if needle.length() == 0 {
    return 0
  }
  let mut rest = src
  let mut n = 0
  while true {
    match rest.find(needle) {
      Some(idx) => {
        n += 1
        rest = rest.unsafe_substring(
          start=idx + needle.length(),
          end=rest.length(),
        )
      }
      None => break
    }
  }
  n
}

///|
/// E62: 各ケースで期待する call_indirect lower の集計
/// `(table_idx, sig_id, 呼び出し回数)`。sig_id は type index 順に canonical
/// signature へ写した番号（`ModulePlan.type_to_sig`）。
fn e2e_e62_sites(id : String) -> Array[(Int32, Int32, Int32)] {
  match id {
    "E62-indirect-scalar-types" => [(0, 0, 1), (0, 1, 1), (0, 2, 1), (0, 3, 1)]
    "E62-indirect-v128" => [(0, 0, 1), (1, 1, 2)]
    "E62-indirect-arg-order" => [(0, 0, 1)]
    "E62-indirect-recursion" => [(0, 0, 6)]
    "E62-indirect-callee-global-mem" => [(0, 0, 2)]
    "E62-indirect-trap-oob"
    | "E62-indirect-trap-oob-neg"
    | "E62-indirect-trap-uninitialized" => [(0, 0, 1)]
    "E62-indirect-trap-mismatch" => [(0, 1, 1)]
    _ => []
  }
}

///|
/// E62: 1 つの call_indirect サイト分の生成コード文字列（self-check 用）。
/// 生成コードと同じく OOB 明示 bounds check → `rt.table_get` → 未初期化検査 →
/// `rt.func_packed` → 型不一致検査 → `fn_sig_<sid>[_ci_p & 0xFFFFF]` 呼び出しの
/// 順に並べる。
fn e2e_e62_site_src(
  table_idx : Int32,
  sig_id : Int32,
  index_expr : String,
  call_result : String,
  args_csv : String,
) -> String {
  let args_suffix = if args_csv == "" { "" } else { ", " + args_csv }
  let call_expr = "(rt.fn_sig_" +
    sig_id.to_string() +
    "[_ci_p & 1048575])(rt" +
    args_suffix +
    ")"
  let call_line = if call_result == "" {
    "  " + call_expr + "\n"
  } else {
    "  let " + call_result + " = " + call_expr + "\n"
  }
  "  if " +
  index_expr +
  ".reinterpret_as_uint() >= rt.tables[" +
  table_idx.to_string() +
  "].length().reinterpret_as_uint() {\n" +
  "    abort(\"wasm trap: out of bounds table access\")\n" +
  "  } else {\n  }\n" +
  "  let _ci_fidx = rt.table_get(" +
  table_idx.to_string() +
  ", " +
  index_expr +
  ")\n" +
  "  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n" +
  "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
  "  if (_ci_p >> 20) != " +
  sig_id.to_string() +
  " {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n" +
  call_line
}

///|
/// E62: Phase 7-indirect の生成コード契約の静的検査。
/// - 各 call_indirect サイトが table ごとの明示 bounds check
///   （`index.reinterpret_as_uint() >= rt.tables[T].length()...` →
///   `abort("wasm trap: out of bounds table access")`）→
///   `let _ci_fidx = rt.table_get(T, index)` → `if _ci_fidx < 0` →
///   `abort("wasm trap: uninitialized table element")` →
///   `let _ci_p = rt.func_packed[_ci_fidx]` → `if (_ci_p >> 20) != SID` →
///   `abort("wasm trap: indirect call type mismatch")` →
///   `(rt.fn_sig_SID[_ci_p & 0xFFFFF])(rt, args...)` の形で lower される
///   （table/sig/回数の集計と guard 順序を検査）。
/// - 引数順・各サイトの index 値（E62-indirect-arg-order / scalar-types /
///   v128 / callee-global-mem / recursion の golden 部分一致）。
fn e2e_e62_generated_ok(id : String, funcs : String) -> Bool {
  let sites = e2e_e62_sites(id)
  if sites.length() == 0 {
    return true
  }
  let table_seen : Map[Int32, Bool] = Map([])
  let mut total = 0
  for s in sites {
    let (tbl, sid, n) = s
    // table ごとの集計は、同じ table を指す最初のエントリで合計回数に対して 1 回だけ
    // 検査する（同じ table の複数シグネチャサイトを合算する）。
    if !table_seen.contains(tbl) {
      table_seen[tbl] = true
      let mut tbl_total = 0
      for s2 in sites {
        let (tbl2, _, n2) = s2
        if tbl2 == tbl {
          tbl_total += n2
        }
      }
      if e2e_e62_count(funcs, "rt.table_get(" + tbl.to_string() + ", ") !=
        tbl_total {
        return false
      }
      if e2e_e62_count(
          funcs,
          ">= rt.tables[" + tbl.to_string() + "].length().reinterpret_as_uint()",
        ) !=
        tbl_total {
        return false
      }
    }
    if e2e_e62_count(funcs, "if (_ci_p >> 20) != " + sid.to_string() + " {") !=
      n {
      return false
    }
    if e2e_e62_count(
        funcs,
        "(rt.fn_sig_" + sid.to_string() + "[_ci_p & 1048575])(rt",
      ) !=
      n {
      return false
    }
    total += n
  }
  if total == 0 {
    return false
  }
  if e2e_e62_count(funcs, "let _ci_fidx = ") != total {
    return false
  }
  if e2e_e62_count(funcs, "let _ci_p = rt.func_packed[_ci_fidx]") != total {
    return false
  }
  if e2e_e62_count(funcs, "if _ci_fidx < 0 {") != total {
    return false
  }
  if e2e_e62_count(funcs, "abort(\"wasm trap: out of bounds table access\")") !=
    total {
    return false
  }
  if e2e_e62_count(funcs, "abort(\"wasm trap: uninitialized table element\")") !=
    total {
    return false
  }
  if e2e_e62_count(funcs, "abort(\"wasm trap: indirect call type mismatch\")") !=
    total {
    return false
  }
  if e2e_e62_count(funcs, "rt.table_get(") != total {
    return false
  }
  // 各サイトの guard 順序（OOB → table_get → 未初期化 → func_packed →
  // 型不一致 → 呼び出し）。
  let p_oob = match funcs.find("wasm trap: out of bounds table access") {
    Some(i) => i
    None => return false
  }
  let p_get = match funcs.find("rt.table_get(") {
    Some(i) => i
    None => return false
  }
  let p_uninit = match funcs.find("wasm trap: uninitialized table element") {
    Some(i) => i
    None => return false
  }
  let p_packed = match funcs.find("rt.func_packed[_ci_fidx]") {
    Some(i) => i
    None => return false
  }
  let p_mismatch = match funcs.find("wasm trap: indirect call type mismatch") {
    Some(i) => i
    None => return false
  }
  let p_call = match funcs.find("(rt.fn_sig_") {
    Some(i) => i
    None => return false
  }
  if !(p_oob < p_get &&
    p_get < p_uninit &&
    p_uninit < p_packed &&
    p_packed < p_mismatch &&
    p_mismatch < p_call) {
    return false
  }
  // Step 4: 既定 ON の静的 indirect call promotion により、不変テーブルの
  // 各 call_indirect には直接 Call の then 枝が追加され、元の間接 lower は
  // 不一致時 fallback の else 枝に残る（bounds check / table_get / guard は
  // 上で全サイト分を検査済み）。golden は fallback 側の引数順と index 値を
  // promotion 後の SSA レジスタ番号で固定する。
  match id {
    "E62-indirect-arg-order" =>
      funcs.contains("let _ci_fidx = rt.table_get(0, v_17)\n") &&
      funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_15, v_16)\n") &&
      !funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_16, v_15)")
    "E62-indirect-scalar-types" =>
      funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_11)\n") &&
      funcs.contains("(rt.fn_sig_1[_ci_p & 1048575])(rt, v_23)\n") &&
      funcs.contains("(rt.fn_sig_2[_ci_p & 1048575])(rt, v_35)\n") &&
      funcs.contains("(rt.fn_sig_3[_ci_p & 1048575])(rt, v_49)\n")
    "E62-indirect-v128" =>
      funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_14, v_15)\n") &&
      funcs.contains("let _ci_fidx = rt.table_get(1, v_47)\n") &&
      funcs.contains("(rt.fn_sig_1[_ci_p & 1048575])(rt, v_44)\n") &&
      funcs.contains("let _ci_fidx = rt.table_get(1, v_79)\n") &&
      funcs.contains("(rt.fn_sig_1[_ci_p & 1048575])(rt, v_76)\n")
    "E62-indirect-callee-global-mem" =>
      funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_12, v_13)\n") &&
      funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_34, v_35)\n")
    "E62-indirect-recursion" =>
      funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_29)\n") &&
      funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_28)\n") &&
      funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_23)\n") &&
      funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_55)\n") &&
      funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_88)\n")
    _ => true
  }
}

///|
/// E63: trim 後の行が `target` と完全一致する行数（S7b のデータ束縛契約検査用）。
fn e2e_e63_exact_line_count(src : String, target : String) -> Int32 {
  let mut n = 0
  for line in @common.split_lines(src) {
    if @common.trim_ascii(line) == target {
      n += 1
    }
  }
  n
}

///|
/// E63: `needle` を含む行数。
fn e2e_e63_line_count(src : String, needle : String) -> Int32 {
  let mut n = 0
  for line in @common.split_lines(src) {
    if line.contains(needle) {
      n += 1
    }
  }
  n
}

///|
/// E63: `needle` を含む行の直後の行（trim 後）が `_w2m_mem_data = rt.mem.data`
/// であるかを数える。`(call を含む行数, 直後が再読込の行数)` を返す。
fn e2e_e63_call_reload_count(src : String, needle : String) -> (Int32, Int32) {
  let lines = @common.split_lines(src)
  let mut calls = 0
  let mut followed = 0
  for i = 0; i < lines.length(); i = i + 1 {
    if lines[i].contains(needle) {
      calls += 1
      if i + 1 < lines.length() &&
        @common.trim_ascii(lines[i + 1]) == "_w2m_mem_data = rt.mem.data" {
        followed += 1
      }
    }
  }
  (calls, followed)
}

///|
/// E63: SIMD S7b の v128 メモリデータ束縛の生成コード契約。
/// - E63-callfree-loop-v128（call なし）: immutable な
///   `let _w2m_mem_data = rt.mem.data` が 1 行だけ、`let mut` 束縛なし、再読込
///   なし。v128.load / v128.store は `_w2m_mem_data` を参照し、`rt.mem.data` は
///   束縛の右辺 1 行だけに現れる。
/// - grow 系（call/call_indirect あり）: `let mut _w2m_mem_data : FixedArray[Byte] =
///   rt.mem.data` が 1 行、call/call_indirect 行の直後に
///   `_w2m_mem_data = rt.mem.data` が 1 行、v128.load/v128.store は
///   `_w2m_mem_data` を参照する。Legacy の grow callee は `rt.mem.grow(` を持つ。
fn e2e_e63_generated_ok(id : String, src : String) -> Bool {
  let uses_load = e2e_e63_line_count(
    src, "@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(",
  )
  let uses_store = e2e_e63_line_count(
    src, "@simd.v128_store(_w2m_mem_data, rt.mem.check_v128(",
  )
  if uses_load < 1 || uses_store < 1 {
    return false
  }
  if src.contains("@simd.v128_load(rt.mem.data") ||
    src.contains("@simd.v128_store(rt.mem.data") {
    return false
  }
  if id == "E63-callfree-loop-v128" {
    return e2e_e63_exact_line_count(src, "let _w2m_mem_data = rt.mem.data") == 1 &&
      e2e_e63_exact_line_count(
        src, "let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data",
      ) ==
      0 &&
      e2e_e63_exact_line_count(src, "_w2m_mem_data = rt.mem.data") == 0 &&
      e2e_e63_line_count(src, "rt.mem.data") == 1 &&
      src.contains("while true")
  }
  // Phase 12 (P10-5): 同一 chunk の定義関数は直接 call。call_indirect だけが
  // `(rt.fn_sig_...` 経由のまま。
  // Step 4: E63-indirect-grow-v128 は既定 ON の promotion により、不変テーブル
  // 経由の呼び出しが then 枝の直接 `f_0(rt, ...)` と fallback の
  // `(rt.fn_sig_...` の両方に lower される。どちらの呼び出し直後にも
  // `_w2m_mem_data` の再読込が必要。
  let is_promoted_indirect = id == "E63-indirect-grow-v128"
  if is_promoted_indirect {
    let (direct_calls, direct_followed) = e2e_e63_call_reload_count(
      src, "f_0(rt,",
    )
    let (indirect_calls, indirect_followed) = e2e_e63_call_reload_count(
      src, "(rt.fn_sig_",
    )
    if direct_calls != 1 ||
      direct_followed != 1 ||
      indirect_calls != 1 ||
      indirect_followed != 1 {
      return false
    }
  } else {
    let (calls, followed) = e2e_e63_call_reload_count(src, "f_0(rt,")
    if calls != 1 || followed != 1 {
      return false
    }
  }
  let expected_reloads = if is_promoted_indirect { 2 } else { 1 }
  if e2e_e63_exact_line_count(
      src, "let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data",
    ) !=
    1 {
    return false
  }
  if e2e_e63_exact_line_count(src, "let _w2m_mem_data = rt.mem.data") != 0 {
    return false
  }
  if e2e_e63_exact_line_count(src, "_w2m_mem_data = rt.mem.data") !=
    expected_reloads {
    return false
  }
  if e2e_e63_line_count(src, "rt.mem.data") != expected_reloads + 1 {
    return false
  }
  if !src.contains("rt.mem.grow(") {
    return false
  }
  if id == "E63-indirect-grow-v128" && !src.contains("rt.table_get(0,") {
    return false
  }
  true
}

///|
/// Phase 8: atomic 67 命令の生成コード契約。
/// - すべて `rt.mem.atomic_*`（Legacy フォールバックなし）を呼ぶ。
/// - スカラー atomic のみの関数なので `_w2m_mem_data` 束縛を出さない。
/// - shared memory は `MEM_SHARED = true`、unshared は `false`。
/// - i64 sub-width の store/rmw/cmpxchg は Legacy と同じ `.to_int()` /
///   `.to_int64()` 変換を含む。
/// - wait/notify と trap 系は runtime の整列検査（`wasm trap: unaligned atomic`）
///   と境界検査を経由する。
fn e2e_e67_generated_ok(id : String, files : Array[@w2m.GeneratedFile]) -> Bool {
  let funcs = e2e_generated_or_empty(files, "chunk_000/funcs.mbt")
  let rt = e2e_generated_or_empty(files, "rt/runtime.mbt")
  let rt_pkg = e2e_generated_or_empty(files, "rt/moon.pkg")
  let mem = e2e_generated_or_empty(files, "rt/memory.mbt")
  let mem_js = e2e_generated_or_empty(files, "rt/memory_shared_js.mbt")
  let mem_nonjs = e2e_generated_or_empty(
    files, "rt/memory_shared_unsupported.mbt",
  )
  let is_shared = id != "E67-atomic-unshared"
  if !funcs.contains("rt.mem.atomic_") {
    return false
  }
  if funcs.contains("_w2m_mem_data") {
    return false
  }
  if !is_shared {
    if !rt.contains("pub const MEM_SHARED : Bool = false") {
      return false
    }
    if !mem.contains("wasm trap: unaligned atomic") {
      return false
    }
  } else {
    if !rt.contains("pub const MEM_SHARED : Bool = true") {
      return false
    }
    if !rt_pkg.contains("\"memory_shared_js.mbt\": [\"js\"]") ||
      !rt_pkg.contains("\"memory_shared_unsupported.mbt\": [\"not\", \"js\"]") {
      return false
    }
    if !mem.contains("pub(all) struct Memory") {
      return false
    }
    if !mem_js.contains("wasm trap: unaligned atomic") ||
      !mem_nonjs.contains("wasm trap: unaligned atomic") {
      return false
    }
  }
  if id == "E67-atomic-load-store" {
    for
      m in [
        "atomic_load_i32", "atomic_load_i64", "atomic_load_i8_u", "atomic_load_i16_u",
        "atomic_load_i64_8_u", "atomic_load_i64_16_u", "atomic_load_i64_32_u", "atomic_store_i32",
        "atomic_store_i64", "atomic_store_8", "atomic_store_16",
      ] {
      if !funcs.contains("rt.mem." + m + "(") {
        return false
      }
    }
    // i64.store8/16/32 の `.to_int()` 切り詰め。
    if !funcs.contains(".to_int()") {
      return false
    }
    if !funcs.contains("@rt.mem_addr(") {
      return false
    }
  }
  if id == "E67-atomic-rmw" {
    if !funcs.contains("rt.mem.atomic_rmw_add_i32(") ||
      !funcs.contains("rt.mem.atomic_rmw32_xchg_u(") {
      return false
    }
    if !funcs.contains(".to_int()") || !funcs.contains(".to_int64()") {
      return false
    }
  }
  if id == "E67-atomic-cmpxchg" {
    if !funcs.contains("rt.mem.atomic_rmw_cmpxchg_i32(") ||
      !funcs.contains("rt.mem.atomic_rmw32_cmpxchg_u(") {
      return false
    }
    if !funcs.contains(".to_int()") || !funcs.contains(".to_int64()") {
      return false
    }
  }
  if id == "E67-atomic-wait-notify-fence" {
    if !funcs.contains("rt.mem.atomic_wait32(") ||
      !funcs.contains("rt.mem.atomic_wait64(") ||
      !funcs.contains("rt.mem.atomic_notify(") ||
      !funcs.contains("rt.mem.atomic_fence()") {
      return false
    }
  }
  if id == "E67-atomic-trap-unaligned" || id == "E67-atomic-trap-oob" {
    if !funcs.contains("rt.mem.atomic_load_i32(@rt.mem_addr(") {
      return false
    }
    if is_shared {
      if !mem_js.contains("pub fn Memory::atomic_load_i32(") ||
        !mem_nonjs.contains("pub fn Memory::atomic_load_i32(") {
        return false
      }
    } else if !mem.contains("pub fn Memory::atomic_load_i32(") {
      return false
    }
  }
  if id == "E67-atomic-unshared" {
    if !funcs.contains("rt.mem.atomic_rmw8_xor_u(") ||
      !funcs.contains("rt.mem.atomic_rmw_xchg_i64(") ||
      !funcs.contains("rt.mem.atomic_notify(") {
      return false
    }
  }
  true
}

///|
fn e2e_run_exec(
  c : E2eCase,
  o : CaseOutcome,
  opts : E2eOptions,
  case_dir : String,
  wasm_path : String,
) -> Unit {
  let mod_name = "ssa_e2e_" + e2e_sanitize(c.id)
  // 1. 期待値を Node engine オラクルで独立に取得
  let oracle_kind = match
    e2e_detect_result_kind_for(c.bytes, e2e_oracle_export(c.id)) {
    Ok(k) => k
    Err(e) => {
      o.check(false, "oracle result kind: \{e}")
      return
    }
  }
  let oracle_res = oracle_run_engine(
    wasm_path,
    e2e_oracle_arg_specs(c.id, c.arg_specs),
    e2e_oracle_export(c.id),
    oracle_kind,
    case_dir,
  )
  let oracle = match oracle_res {
    Ok(r) => {
      o.oracle = Some(r)
      Some(r)
    }
    Err(e) => {
      o.check(false, "oracle run: \{e}")
      None
    }
  }
  match oracle {
    Some(r) =>
      o.check(
        r.status == c.expected_status && r.value == c.expected_value,
        "oracle-expectation expected=(\{c.expected_status},\{c.expected_value}) actual=(\{r.status},\{r.value})",
      )
    None => o.check(false, "oracle-expectation (oracle unavailable)")
  }
  // 2. strict SSA で transpile し、統計断言を行う
  let out_res : Result[@w2m.TranspileOutput, String] = try {
    let m = @w2m.decode(c.bytes)
    let cfg : @w2m.TranspileConfig = @w2m.TranspileConfig::default(mod_name)
    let ssa : @w2m.SsaOptions = { simplify: [], verify_each_pass: false, }
    Ok(@w2m.transpile_with_ssa(m, cfg, ssa))
  } catch {
    e => Err("\{e}")
  }
  let out = match out_res {
    Ok(v) => v
    Err(e) => {
      o.check(false, "transpile: \{e}")
      return
    }
  }
  o.stats = Some(out.stats)
  o.check(
    e2e_stats_match(out.stats, c),
    "ssa-stats expected=(\{c.expected_ssa_functions}) actual=(\{out.stats.ssa_functions})",
  )
  let expected_ops = e2e_expected_ops(c.id)
  o.check(
    e2e_ops_match(out.stats, expected_ops),
    "ssa-op-counts expected=[\{@common.join_strings(expected_ops, ",")}] " +
    "actual=[\{e2e_format_reasons(out.stats.ssa_op_counts)}]",
  )
  // 3. 生成パッケージを書き出す
  match e2e_write_package(case_dir, out) {
    Ok(_) => o.check(true, "write-package")
    Err(e) => {
      o.check(false, "write-package: \{e}")
      return
    }
  }
  // 4. runner を生成して native release ビルド
  let kind = match e2e_detect_result_kind(c.bytes) {
    Ok(k) => k
    Err(e) => {
      o.check(false, "detect result kind: \{e}")
      return
    }
  }
  let arg_exprs = c.arg_specs.map(fn(s) { e2e_arg_expr(s) })
  match e2e_runner_build(case_dir, mod_name, kind, arg_exprs, opts.moon_bin) {
    Ok(_) => o.check(true, "runner-build")
    Err(e) => {
      o.check(false, "runner-build: \{e}")
      return
    }
  }
  // 5. 実行して期待値と比較
  let actual = match e2e_runner_run(case_dir) {
    Ok(r) => {
      o.actual = Some(r)
      r
    }
    Err(e) => {
      o.check(false, "runner-run: \{e}")
      return
    }
  }
  o.check(
    actual.status == c.expected_status && actual.value == c.expected_value,
    "runner-value expected=(\{c.expected_status},\{c.expected_value}) actual=(\{actual.status},\{actual.value})",
  )
  match o.oracle {
    Some(or) =>
      o.check(
        actual == or,
        "differential oracle=(\{or.status},\{or.value},host=\{or.host_calls}) runner=(\{actual.status},\{actual.value},host=\{actual.host_calls})",
      )
    None => o.check(false, "differential (oracle unavailable)")
  }
  // E47: 部分 store 失敗時のメモリ不変。
  // runner は abort で終了するため trap 後メモリを観測できない。Node の
  // trap 後メモリ（同じ wasm の独立実行）で「成功した store8 だけが残る」こと、
  // 生成された rt の checked store が検査→書き込みの順であることを確認する。
  if c.id == "E47-partial-store-unchanged" {
    match oracle_run_engine_mem_after_trap(wasm_path, "f", 65532, 4, case_dir) {
      Ok(hex) =>
        o.check(
          e2e_mem_hex_match(hex, e2e_e47_partial_expected_mem()),
          "post-trap memory expected=\{e2e_e47_partial_expected_mem()} actual=\{hex}",
        )
      Err(e) => o.check(false, "post-trap memory oracle: \{e}")
    }
    match e2e_find_generated(out.files, "rt/memory.mbt") {
      Some(rt_src) =>
        o.check(
          e2e_memory_store_guard_ok(rt_src, "store_i32"),
          "generated rt store_i32 checks bounds before writing",
        )
      None => o.check(false, "generated rt/memory.mbt not found")
    }
  }
  // E48: 16B OOB store の部分書き込み不変。E47 と同じく runner は abort で
  // trap 後メモリを観測できないため、Node の trap 後メモリ（同じ wasm の独立
  // 実行）で 16 バイトが不変であること、生成コードが check_v128（16B 境界）を
  // 経由していること、rt の check_v128 が検査だけを行うことを確認する。
  if c.id == "E48-partial-store-unchanged" {
    match
      oracle_run_engine_mem_after_trap(wasm_path, "f", 65520, 16, case_dir) {
      Ok(hex) =>
        o.check(
          e2e_mem_hex_match(hex, e2e_e48_partial_expected_mem()),
          "post-trap memory expected=\{e2e_e48_partial_expected_mem()} actual=\{hex}",
        )
      Err(e) => o.check(false, "post-trap memory oracle: \{e}")
    }
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        o.check(
          e2e_v128_mem_checked_ok(src, true),
          "generated v128.store goes through rt.mem.check_v128",
        )
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
    match e2e_find_generated(out.files, "rt/memory.mbt") {
      Some(rt_src) =>
        o.check(
          e2e_check_v128_guard_ok(rt_src),
          "generated rt check_v128 checks 16 bytes before returning the address",
        )
      None => o.check(false, "generated rt/memory.mbt not found")
    }
  }
  // E48: 16B load も check_v128 を経由していること（境界検査の取りこぼし防止）。
  if c.id == "E48-load" {
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        o.check(
          e2e_v128_mem_checked_ok(src, false),
          "generated v128.load goes through rt.mem.check_v128",
        )
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
  }
  // E49: 生成された chunk の `@simd.*` が `check_bytes(..., width)` を正しい
  // アクセス幅で経由していることの静的検査（拡張 load は 8B、splat/zero/lane は
  // 1/2/4/8B）。境界検査の取りこぼし・幅の取り違えを検出する。
  let expected_calls = e2e_e49_expected_checked_calls(c.id)
  if expected_calls.length() > 0 {
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        for entry in expected_calls {
          let (call, width, lane) = entry
          o.check(
            e2e_e49_call_checked(src, call, width, lane),
            "generated @simd." +
            call +
            " goes through check_bytes with width " +
            width.to_string(),
          )
        }
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
  }
  // E49: OOB な lane store の部分書き込み不変。E48 と同じく runner は abort で
  // trap 後メモリを観測できないため、Node の trap 後メモリで 16 バイトが不変で
  // あること、rt の check_bytes が幅込み境界検査だけを行うことを確認する。
  if c.id == "E49-partial-lane-store-unchanged" {
    match
      oracle_run_engine_mem_after_trap(wasm_path, "f", 65520, 16, case_dir) {
      Ok(hex) =>
        o.check(
          e2e_mem_hex_match(hex, e2e_e49_partial_expected_mem()),
          "post-trap memory expected=\{e2e_e49_partial_expected_mem()} actual=\{hex}",
        )
      Err(e) => o.check(false, "post-trap memory oracle: \{e}")
    }
    match e2e_find_generated(out.files, "rt/memory.mbt") {
      Some(rt_src) =>
        o.check(
          e2e_check_bytes_guard_ok(rt_src),
          "generated rt check_bytes checks width bytes before returning the address",
        )
      None => o.check(false, "generated rt/memory.mbt not found")
    }
  }
  // E51: S4a 7 命令の生成コード契約（@simd 呼び出し名・引数数・shuffle lane
  // 即値 0/15/16/31）の静的検査。
  if c.id.has_prefix("E51-") {
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        o.check(
          e2e_e51_generated_ok(c.id, src),
          "generated @simd calls for " + c.id + " match the S4a contract",
        )
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
  }
  // E52: S4b 17 命令の生成コード契約（実 API 名・引数数・shift の 7 回と
  // 呼び出し側マスクなし）の静的検査。
  if c.id.has_prefix("E52-") {
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        o.check(
          e2e_e52_generated_ok(c.id, src),
          "generated @simd calls for " + c.id + " match the S4b contract",
        )
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
  }
  // E53: S4c 36 命令の生成コード契約（実 API 名・2 引数・V128 マスクのまま
  // int 化しない）の静的検査。
  if c.id.has_prefix("E53-") {
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        o.check(
          e2e_e53_generated_ok(c.id, src),
          "generated @simd calls for " + c.id + " match the S4c contract",
        )
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
  }
  // E54: S4d 18 命令の生成コード契約（実 API 名・引数数・shift の 7 回と
  // 呼び出し側マスクなし）の静的検査。
  if c.id.has_prefix("E54-") {
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        o.check(
          e2e_e54_generated_ok(c.id, src),
          "generated @simd calls for " + c.id + " match the S4d contract",
        )
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
  }
  // E55: S4e 20 命令の生成コード契約（実 API 名・引数数・shift の 7 回と
  // 呼び出し側マスクなし）の静的検査。
  if c.id.has_prefix("E55-") {
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        o.check(
          e2e_e55_generated_ok(c.id, src),
          "generated @simd calls for " + c.id + " match the S4e contract",
        )
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
  }
  // E56: S4f 33 命令の生成コード契約（実 API 名・引数数・呼び出し回数・
  // 結果を V128 のまま int 化しない）の静的検査。
  if c.id.has_prefix("E56-") {
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        o.check(
          e2e_e56_generated_ok(c.id, src),
          "generated @simd calls for " + c.id + " match the S4f contract",
        )
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
  }
  // E57: S5a 36 命令の生成コード契約（実 API 名・引数数・呼び出し回数・
  // replace_lane の (v, x, lane) 引数順・extract_lane の lane 即値分布）の
  // 静的検査。
  if c.id.has_prefix("E57-") {
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        o.check(
          e2e_e57_generated_ok(c.id, src),
          "generated @simd calls for " + c.id + " match the S5a contract",
        )
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
  }
  // E58: S5b 22 命令の生成コード契約（実 API 名・引数数・呼び出し回数・
  // 比較/変換結果を V128 のまま int 化しないこと）の静的検査。
  if c.id.has_prefix("E58-") {
    match e2e_find_generated(out.files, "chunk_000/funcs.mbt") {
      Some(src) =>
        o.check(
          e2e_e58_generated_ok(c.id, src),
          "generated @simd calls for " + c.id + " match the S5b contract",
        )
      None => o.check(false, "generated chunk_000/funcs.mbt not found")
    }
  }
  // E59: Phase 7-global の global 読み書き・DCE・ビット保持初期化・v128
  // `@simd` import・global export の生成コード契約。
  if c.id.has_prefix("E59-") {
    o.check(
      e2e_e59_generated_ok(
        c.id,
        e2e_generated_or_empty(out.files, "chunk_000/funcs.mbt"),
        e2e_generated_or_empty(out.files, "boot/register.mbt"),
        e2e_generated_or_empty(out.files, "chunk_000/moon.pkg"),
        e2e_generated_or_empty(out.files, "boot/module.mbt"),
      ),
      "generated global code for " +
      c.id +
      " matches the Phase 7-global contract",
    )
  }
  // E61: Phase 7-call / Phase 12 (P10-5) の生成コード契約（同一 chunk の
  // 直接呼び出し `f_N(rt, ...` 形・0 結果の式文・未使用結果の `let _ =`）の
  // 静的検査。
  if c.id.has_prefix("E61-") {
    o.check(
      e2e_e61_generated_ok(
        c.id,
        e2e_generated_or_empty(out.files, "chunk_000/funcs.mbt"),
      ),
      "generated direct-call code for " +
      c.id +
      " matches the Phase 7-call contract",
    )
  }
  // S6b: E57/E60 の signaling NaN quieting と pmin/pmax ヘルパ契約（対象演算の
  // ラップ・chunk 先頭のヘルパ定義 1 個と順序・pmin/pmax の比較 + bitselect
  // ヘルパ呼び出し・ヘルパ不要ケースの非生成）の静的検査。
  if c.id.has_prefix("E57-") || c.id.has_prefix("E60-") {
    o.check(
      e2e_s6b_generated_ok(
        c.id,
        e2e_generated_or_empty(out.files, "chunk_000/funcs.mbt"),
        e2e_generated_or_empty(out.files, "chunk_000/moon.pkg"),
      ),
      "generated code for " +
      c.id +
      " matches the S6b quiet/pminpmax helper contract",
    )
  }
  // E62: Phase 7-indirect の生成コード契約（OOB bounds check・`rt.table_get`・
  // 未初期化/型不一致 abort 文言・`rt.func_packed`・`fn_sig` 呼び出し・
  // table/sig 集計と guard 順序・引数順）の静的検査。
  if c.id.has_prefix("E62-") {
    o.check(
      e2e_e62_generated_ok(
        c.id,
        e2e_generated_or_empty(out.files, "chunk_000/funcs.mbt"),
      ),
      "generated indirect-call code for " +
      c.id +
      " matches the Phase 7-indirect contract",
    )
  }
  // E63: SIMD S7b の v128 メモリデータ束縛（call-free は immutable 束縛のみ、
  // call/grow は mutable 束縛 + call 直後の再読込）の生成コード契約。
  if c.id.has_prefix("E63-") {
    o.check(
      e2e_e63_generated_ok(
        c.id,
        e2e_generated_or_empty(out.files, "chunk_000/funcs.mbt"),
      ),
      "generated memory data binding for " + c.id + " matches the S7b contract",
    )
  }
  // E67: atomic 67 命令の生成コード契約（runtime 呼び出し・変換・shared flag・
  // 整列 trap ガード）の静的検査。
  if c.id.has_prefix("E67-") {
    o.check(
      e2e_e67_generated_ok(c.id, out.files),
      "generated atomic code for " + c.id + " matches the Phase 8 contract",
    )
  }
}

///|
fn e2e_run_case(c : E2eCase, opts : E2eOptions) -> CaseOutcome {
  let o : CaseOutcome = {
    id: c.id,
    fixture: c.fixture,
    title: c.title,
    passed: true,
    cells: 0,
    cells_passed: 0,
    failures: [],
    actual: None,
    oracle: None,
    reject_message: None,
    stats: None,
  }
  let case_dir = @common.path_join(opts.work_root, e2e_sanitize(c.id))
  let _ = @sys.remove_dir_all(case_dir)
  if @sys.mkdir_p(case_dir) != 0 {
    o.check(false, "failed to create work directory: \{case_dir}")
    return o
  }
  let wasm_path = @common.path_join(case_dir, "input.wasm")
  if @sys.write_file(wasm_path, c.bytes) != 0 {
    o.check(false, "failed to write input.wasm")
    return o
  }
  match c.mode {
    StrictReject => e2e_run_reject(c, o, case_dir)
    Strict => e2e_run_exec(c, o, opts, case_dir, wasm_path)
  }
  o
}

///|
/// 値の 1 ニブル（または trap 名・void）を改ざんした文字列を作る。
fn e2e_tamper_value(v : String) -> String {
  if v == "void" {
    return "i32:0x00000000"
  }
  if v.has_prefix("trap:") {
    return "trap:tampered"
  }
  let n = v.length()
  if n == 0 {
    return "tampered"
  }
  let sb = StringBuilder()
  for i = 0; i < n - 1; i = i + 1 {
    sb.write_char(v.get_char(i).unwrap())
  }
  let last = v.get_char(n - 1).unwrap()
  sb.write_char(if last == '0' { '1' } else { '0' })
  sb.to_string()
}

///|
/// `--self-check`。比較器が改ざんを検出できることを確認する。
/// (a) 期待値の 1 ビット改ざん → runner 値比較で不一致になること
/// (b) runner 出力の改ざん → オラクル比較で不一致になること
/// (c) strict 拒否ケースの期待エラー文字列の改ざん → 検出できること
fn e2e_self_check(
  cases : Array[E2eCase],
  outcomes : Array[CaseOutcome],
) -> (Int32, Int32) {
  let mut detected = 0
  let mut total = 0
  for i, c in cases {
    let o = outcomes[i]
    match c.mode {
      StrictReject =>
        match o.reject_message {
          Some(msg) => {
            total += 1
            let base = match c.expected_error {
              Some(e) => e
              None => ""
            }
            let tampered = base + "_tampered"
            let would_pass = msg.contains("strict SSA") &&
              msg.contains(tampered)
            if !would_pass {
              detected += 1
            }
          }
          None => ()
        }
      _ => {
        match o.actual {
          Some(actual) => {
            total += 1
            let tampered_expected : OracleResult = {
              status: c.expected_status,
              value: e2e_tamper_value(c.expected_value),
              host_calls: actual.host_calls,
            }
            if tampered_expected != actual {
              detected += 1
            }
          }
          None => ()
        }
        match (o.actual, o.oracle) {
          (Some(actual), Some(or)) => {
            total += 1
            let tampered_actual : OracleResult = {
              status: actual.status,
              value: e2e_tamper_value(actual.value),
              host_calls: actual.host_calls,
            }
            if tampered_actual != or {
              detected += 1
            }
          }
          _ => ()
        }
        // (d) Phase 4: 統計期待値の改ざん（ssa_functions を +1）を検出できること。
        match o.stats {
          Some(stats) => {
            total += 1
            let tampered_stats : @w2m.TranspileStats = {
              ..stats,
              ssa_functions: stats.ssa_functions + 1,
            }
            if !e2e_stats_match(tampered_stats, c) {
              detected += 1
            }
            // (e) 期待 op 名の改ざん（存在しない op 名の追加）を検出できること。
            let expected_ops = e2e_expected_ops(c.id)
            if expected_ops.length() > 0 {
              total += 1
              let tampered_ops : Array[String] = []
              for op in expected_ops {
                tampered_ops.push(op)
              }
              tampered_ops.push("tampered.op")
              if !e2e_ops_match(stats, tampered_ops) {
                detected += 1
              }
            }
          }
          None => ()
        }
        // (f) Phase 7-memory-1: E47 の trap 後メモリ hex 比較の改ざん検出。
        // runner は abort で trap 後メモリを観測できないため、Node 側の値と
        // 生成 rt の検査順を別セルで確認する。ここではその hex 比較器が
        // 1 nibble の改ざんを検出できることを固定する。
        if c.id == "E47-partial-store-unchanged" {
          total += 1
          if !e2e_mem_hex_match(
              e2e_e47_partial_expected_mem(),
              e2e_tamper_hex(e2e_e47_partial_expected_mem()),
            ) {
            detected += 1
          }
        }
        // (g) SIMD S3a: E48 の trap 後 16B メモリ hex 比較と、生成コードの
        // check_v128 経由・16B 境界式の静的検査が改ざんを検出できること。
        if c.id == "E48-partial-store-unchanged" {
          total += 1
          if !e2e_mem_hex_match(
              e2e_e48_partial_expected_mem(),
              e2e_tamper_hex(e2e_e48_partial_expected_mem()),
            ) {
            detected += 1
          }
          // 境界検査を経由しない v128.store（plain mem_addr）は不合格になる。
          total += 1
          if !e2e_v128_mem_checked_ok(
              "@simd.v128_store(_w2m_mem_data, @rt.mem_addr(v_0, 0), v_1)", true,
            ) {
            detected += 1
          }
          // S7b: 束縛を使わず `rt.mem.data` を直接埋め込む旧形は不合格になる
          // （境界検査があってもデータ束縛の契約を満たさない）。
          total += 1
          if !e2e_v128_mem_checked_ok(
              "@simd.v128_store(rt.mem.data, rt.mem.check_v128(@rt.mem_addr(v_0, 0)), v_1)",
              true,
            ) {
            detected += 1
          }
          // 16B 幅でない check_v128（8B の limit）や、書き込みを含む実装は不合格。
          let tampered_rt = "pub fn Memory::check_v128(self : Memory, addr : Int) -> Int32 {\n" +
            "  let limit = self.byte_len - 8\n" +
            "  if limit < 0 { abort(\"wasm trap: out of bounds memory access\") }\n" +
            "  addr\n" +
            "}\n"
          total += 1
          if !e2e_check_v128_guard_ok(tampered_rt) {
            detected += 1
          }
        }
        // (h) SIMD S3b: E49 の trap 後メモリ hex 比較、check_bytes 経由・幅の
        // 静的検査、rt check_bytes の幅式検査が改ざんを検出できること。
        if c.id == "E49-partial-lane-store-unchanged" {
          total += 1
          if !e2e_mem_hex_match(
              e2e_e49_partial_expected_mem(),
              e2e_tamper_hex(e2e_e49_partial_expected_mem()),
            ) {
            detected += 1
          }
          // check_bytes を経由しない store64_lane（plain mem_addr）は不合格。
          total += 1
          if !e2e_e49_call_checked(
              "@simd.v128_store64_lane(_w2m_mem_data, @rt.mem_addr(v_0, 0), v_1, 1)",
              "v128_store64_lane", 8, true,
            ) {
            detected += 1
          }
          // S7b: 束縛を使わず `rt.mem.data` を直接埋め込む旧形は不合格になる。
          total += 1
          if !e2e_e49_call_checked(
              "@simd.v128_store64_lane(rt.mem.data, rt.mem.check_bytes(@rt.mem_addr(v_0, 0), 8), v_1, 1)",
              "v128_store64_lane", 8, true,
            ) {
            detected += 1
          }
          // 幅違い（8B のはずが 16B）を渡す生成コードは不合格。
          total += 1
          if !e2e_e49_call_checked(
              "@simd.v128_store64_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, 0), 16), v_1, 1)",
              "v128_store64_lane", 8, true,
            ) {
            detected += 1
          }
          // 拡張 load の幅取り違え（8B のはずが 16B）も不合格。
          total += 1
          if !e2e_e49_call_checked(
              "@simd.v128_load8x8_s(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, 0), 16))",
              "v128_load8x8_s", 8, false,
            ) {
            detected += 1
          }
          // rt check_bytes の幅式を固定値（16）にした実装は不合格。
          let tampered_rt = "pub fn Memory::check_bytes(self : Memory, addr : Int, width : Int) -> Int32 {\n" +
            "  let limit = self.byte_len - 16\n" +
            "  if limit < 0 { abort(\"wasm trap: out of bounds memory access\") }\n" +
            "  addr\n" +
            "}\n"
          total += 1
          if !e2e_check_bytes_guard_ok(tampered_rt) {
            detected += 1
          }
        }
        // (i) SIMD S4a: E51 の生成コード検査（呼び出し名・引数数・shuffle lane
        // 即値）が改ざんを検出できること。
        if c.id == "E51-logic" {
          // andnot の呼び出しが欠けた生成コードは不合格。
          total += 1
          if !e2e_e51_generated_ok(
              "E51-logic", "@simd.v128_not(v_0)\n@simd.v128_and_(v_1, v_2)\n@simd.v128_or_(v_3, v_4)",
            ) {
            detected += 1
          }
        }
        if c.id == "E51-bitselect" {
          // 引数 2 個（mask 欠落）の bitselect は不合格。
          total += 1
          if !e2e_e51_generated_ok(
              "E51-bitselect", "@simd.v128_bitselect(v_0, v_1)",
            ) {
            detected += 1
          }
        }
        if c.id == "E51-shuffle" {
          // lane 即値 31 を 32 に改ざんした呼び出しは不合格。
          total += 1
          if !e2e_e51_generated_ok(
              "E51-shuffle", "@simd.i8x16_shuffle(v_0, v_1, 0, 15, 16, 32, 1, 14, 17, 30, 2, 13, 18, 29, 3, 12, 19, 28)",
            ) {
            detected += 1
          }
          // 引数 17 個（16 lane の欠落）も不合格。
          total += 1
          if !e2e_e51_generated_ok(
              "E51-shuffle", "@simd.i8x16_shuffle(v_0, v_1, 0, 15, 16, 31, 1, 14, 17, 30, 2, 13, 18, 29, 3, 12, 19)",
            ) {
            detected += 1
          }
        }
        if c.id == "E51-swizzle" {
          // 引数 1 個（indices 欠落）の swizzle は不合格。
          total += 1
          if !e2e_e51_generated_ok("E51-swizzle", "@simd.i8x16_swizzle(v_0)") {
            detected += 1
          }
        }
        // (j) SIMD S4b: E52 の生成コード検査（実 API 名・引数数・shift の
        // 呼び出し回数と呼び出し側マスク禁止）が改ざんを検出できること。
        if c.id == "E52-unary" {
          // popcnt の欠落した生成コードは不合格。
          total += 1
          if !e2e_e52_generated_ok(
              "E52-unary", "@simd.i8x16_abs(v_0)\n@simd.i8x16_neg(v_1)\n",
            ) {
            detected += 1
          }
          // 実 API（1 引数）と違う 2 引数の abs も不合格。
          total += 1
          if !e2e_e52_generated_ok(
              "E52-unary", "@simd.i8x16_abs(v_0, v_1)\n@simd.i8x16_neg(v_1)\n@simd.i8x16_popcnt(v_2)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E52-addsub" {
          // add_sat_s が通常の add に化けた生成コードは不合格。
          total += 1
          if !e2e_e52_generated_ok(
              "E52-addsub", "@simd.i8x16_add(v_0, v_1)\n@simd.i8x16_sub(v_1, v_2)\n@simd.i8x16_add(v_2, v_3)\n@simd.i8x16_add_sat_u(v_3, v_4)\n@simd.i8x16_sub_sat_s(v_4, v_5)\n@simd.i8x16_sub_sat_u(v_5, v_6)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E52-minmax-avgr" {
          // avgr_u の欠落した生成コードは不合格。
          total += 1
          if !e2e_e52_generated_ok(
              "E52-minmax-avgr", "@simd.i8x16_min_s(v_0, v_1)\n@simd.i8x16_min_u(v_1, v_2)\n@simd.i8x16_max_s(v_2, v_3)\n@simd.i8x16_max_u(v_3, v_4)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E52-shift-shl" {
          // 呼び出し側の `& 7` を付けた 1 回を含む 7 回は不合格。
          total += 1
          if !e2e_e52_generated_ok(
              "E52-shift-shl", "@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1 & 7)\n",
            ) {
            detected += 1
          }
          // 6 回（1 count 欠落）も不合格。
          total += 1
          if !e2e_e52_generated_ok(
              "E52-shift-shl", "@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1)\n@simd.i8x16_shl(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        // (k) SIMD S4c: E53 の生成コード検査（実 API 名・2 引数・呼び出し回数・
        // 比較結果を int 化しないこと）が改ざんを検出できること。
        if c.id == "E53-i8x16" {
          // ge_u の欠落した生成コードは不合格。
          total += 1
          if !e2e_e53_generated_ok(
              "E53-i8x16", "@simd.i8x16_eq(v_0, v_1)\n@simd.i8x16_ne(v_0, v_1)\n@simd.i8x16_lt_s(v_0, v_1)\n@simd.i8x16_lt_u(v_0, v_1)\n@simd.i8x16_gt_s(v_0, v_1)\n@simd.i8x16_gt_u(v_0, v_1)\n@simd.i8x16_le_s(v_0, v_1)\n@simd.i8x16_le_u(v_0, v_1)\n@simd.i8x16_ge_s(v_0, v_1)\n",
            ) {
            detected += 1
          }
          // eq の結果を `.reinterpret_as_int()` で i32 化した生成コードは不合格
          // （比較結果は V128 マスクのまま）。
          total += 1
          if !e2e_e53_generated_ok(
              "E53-i8x16", "@simd.i8x16_eq(v_0, v_1).reinterpret_as_int()\n@simd.i8x16_ne(v_0, v_1)\n@simd.i8x16_lt_s(v_0, v_1)\n@simd.i8x16_lt_u(v_0, v_1)\n@simd.i8x16_gt_s(v_0, v_1)\n@simd.i8x16_gt_u(v_0, v_1)\n@simd.i8x16_le_s(v_0, v_1)\n@simd.i8x16_le_u(v_0, v_1)\n@simd.i8x16_ge_s(v_0, v_1)\n@simd.i8x16_ge_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E53-i16x8" {
          // lt_s が lt_u に化けた生成コードは不合格（s/u の取り違え）。
          total += 1
          if !e2e_e53_generated_ok(
              "E53-i16x8", "@simd.i16x8_eq(v_0, v_1)\n@simd.i16x8_ne(v_0, v_1)\n@simd.i16x8_lt_u(v_0, v_1)\n@simd.i16x8_lt_u(v_0, v_1)\n@simd.i16x8_gt_s(v_0, v_1)\n@simd.i16x8_gt_u(v_0, v_1)\n@simd.i16x8_le_s(v_0, v_1)\n@simd.i16x8_le_u(v_0, v_1)\n@simd.i16x8_ge_s(v_0, v_1)\n@simd.i16x8_ge_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E53-i32x4" {
          // 引数 1 個の i32x4_eq は不合格（2 引数契約）。
          total += 1
          if !e2e_e53_generated_ok(
              "E53-i32x4", "@simd.i32x4_eq(v_0)\n@simd.i32x4_ne(v_0, v_1)\n@simd.i32x4_lt_s(v_0, v_1)\n@simd.i32x4_lt_u(v_0, v_1)\n@simd.i32x4_gt_s(v_0, v_1)\n@simd.i32x4_gt_u(v_0, v_1)\n@simd.i32x4_le_s(v_0, v_1)\n@simd.i32x4_le_u(v_0, v_1)\n@simd.i32x4_ge_s(v_0, v_1)\n@simd.i32x4_ge_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E53-i64x2" {
          // 各 API が 1 回ずつ（等値対が欠落）の生成コードは不合格。
          total += 1
          if !e2e_e53_generated_ok(
              "E53-i64x2", "@simd.i64x2_eq(v_0, v_1)\n@simd.i64x2_ne(v_0, v_1)\n@simd.i64x2_lt_s(v_0, v_1)\n@simd.i64x2_gt_s(v_0, v_1)\n@simd.i64x2_le_s(v_0, v_1)\n@simd.i64x2_ge_s(v_0, v_1)\n",
            ) {
            detected += 1
          }
          // 2 回目はあるが ge_s の結果を int 化した生成コードは不合格。
          let with_int_use = "@simd.i64x2_eq(v_0, v_1)\n@simd.i64x2_eq(v_0, v_1)\n@simd.i64x2_ne(v_0, v_1)\n@simd.i64x2_ne(v_0, v_1)\n@simd.i64x2_lt_s(v_0, v_1)\n@simd.i64x2_lt_s(v_0, v_1)\n@simd.i64x2_gt_s(v_0, v_1)\n@simd.i64x2_gt_s(v_0, v_1)\n@simd.i64x2_le_s(v_0, v_1)\n@simd.i64x2_le_s(v_0, v_1)\n@simd.i64x2_ge_s(v_0, v_1)\n@simd.i64x2_ge_s(v_0, v_1).reinterpret_as_int()\n"
          total += 1
          if !e2e_e53_generated_ok("E53-i64x2", with_int_use) {
            detected += 1
          }
        }
        // (l) SIMD S4d: E54 の生成コード検査（実 API 名・引数数・shift の
        // 呼び出し回数と呼び出し側マスク禁止・q15 の取り違え）が改ざんを
        // 検出できること。
        if c.id == "E54-unary" {
          // neg の欠落した生成コードは不合格。
          total += 1
          if !e2e_e54_generated_ok("E54-unary", "@simd.i16x8_abs(v_0)\n") {
            detected += 1
          }
          // 実 API（1 引数）と違う 2 引数の abs も不合格。
          total += 1
          if !e2e_e54_generated_ok(
              "E54-unary", "@simd.i16x8_abs(v_0, v_1)\n@simd.i16x8_neg(v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E54-addsub" {
          // add_sat_s が通常の add に化けた生成コードは不合格。
          total += 1
          if !e2e_e54_generated_ok(
              "E54-addsub", "@simd.i16x8_add(v_0, v_1)\n@simd.i16x8_sub(v_1, v_2)\n@simd.i16x8_add(v_2, v_3)\n@simd.i16x8_add_sat_u(v_3, v_4)\n@simd.i16x8_sub_sat_s(v_4, v_5)\n@simd.i16x8_sub_sat_u(v_5, v_6)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E54-minmax-avgr" {
          // avgr_u の欠落した生成コードは不合格。
          total += 1
          if !e2e_e54_generated_ok(
              "E54-minmax-avgr", "@simd.i16x8_min_s(v_0, v_1)\n@simd.i16x8_min_u(v_1, v_2)\n@simd.i16x8_max_s(v_2, v_3)\n@simd.i16x8_max_u(v_3, v_4)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E54-q15mulr" {
          // q15mulr_sat_s が通常の mul に化けた生成コードは不合格
          // （丸めと飽和の欠落を検出する）。
          total += 1
          if !e2e_e54_generated_ok("E54-q15mulr", "@simd.i16x8_mul(v_0, v_1)\n") {
            detected += 1
          }
        }
        if c.id == "E54-shift-shl" {
          // 呼び出し側の `& 15` を付けた 1 回を含む 7 回は不合格。
          total += 1
          if !e2e_e54_generated_ok(
              "E54-shift-shl", "@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1 & 15)\n",
            ) {
            detected += 1
          }
          // 6 回（1 count 欠落）も不合格。
          total += 1
          if !e2e_e54_generated_ok(
              "E54-shift-shl", "@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1)\n@simd.i16x8_shl(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        // (m) SIMD S4e: E55 の生成コード検査（実 API 名・引数数・shift の
        // 呼び出し回数と呼び出し側マスク禁止・s/u 取り違え・V128 のまま）が
        // 改ざんを検出できること。
        if c.id == "E55-i32x4-unary" {
          // neg の欠落した生成コードは不合格。
          total += 1
          if !e2e_e55_generated_ok("E55-i32x4-unary", "@simd.i32x4_abs(v_0)\n") {
            detected += 1
          }
          // 実 API（1 引数）と違う 2 引数の abs も不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i32x4-unary", "@simd.i32x4_abs(v_0, v_1)\n@simd.i32x4_neg(v_1)\n",
            ) {
            detected += 1
          }
          // abs の結果を `.reinterpret_as_int()` で i32 化した生成コードは不合格
          // （i32x4 演算の結果は V128 のまま）。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i32x4-unary", "@simd.i32x4_abs(v_0).reinterpret_as_int()\n@simd.i32x4_neg(v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i32x4-addsub" {
          // sub が欠落した（add が 2 回）生成コードは不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i32x4-addsub", "@simd.i32x4_add(v_0, v_1)\n@simd.i32x4_add(v_1, v_2)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i32x4-mul" {
          // mul が add に化けた生成コードは不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i32x4-mul", "@simd.i32x4_add(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i32x4-minmax" {
          // max_u の欠落した生成コードは不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i32x4-minmax", "@simd.i32x4_min_s(v_0, v_1)\n@simd.i32x4_min_u(v_1, v_2)\n@simd.i32x4_max_s(v_2, v_3)\n",
            ) {
            detected += 1
          }
          // min_u が min_s に化けた（s/u 取り違え）生成コードは不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i32x4-minmax", "@simd.i32x4_min_s(v_0, v_1)\n@simd.i32x4_min_s(v_1, v_2)\n@simd.i32x4_max_s(v_2, v_3)\n@simd.i32x4_max_u(v_3, v_4)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i32x4-shift-shl" {
          // 呼び出し側の `& 31` を付けた 1 回を含む 7 回は不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i32x4-shift-shl", "@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1 & 31)\n",
            ) {
            detected += 1
          }
          // 6 回（1 count 欠落）も不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i32x4-shift-shl", "@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1)\n@simd.i32x4_shl(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i32x4-shift-shr-s" {
          // 1 回が shr_u に化けた（s/u 取り違え）生成コードは不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i32x4-shift-shr-s", "@simd.i32x4_shr_s(v_0, v_1)\n@simd.i32x4_shr_s(v_0, v_1)\n@simd.i32x4_shr_s(v_0, v_1)\n@simd.i32x4_shr_s(v_0, v_1)\n@simd.i32x4_shr_s(v_0, v_1)\n@simd.i32x4_shr_s(v_0, v_1)\n@simd.i32x4_shr_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i32x4-shift-shr-u" {
          // 呼び出し側の `& 31` を付けた 1 回を含む 7 回は不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i32x4-shift-shr-u", "@simd.i32x4_shr_u(v_0, v_1)\n@simd.i32x4_shr_u(v_0, v_1)\n@simd.i32x4_shr_u(v_0, v_1)\n@simd.i32x4_shr_u(v_0, v_1)\n@simd.i32x4_shr_u(v_0, v_1)\n@simd.i32x4_shr_u(v_0, v_1)\n@simd.i32x4_shr_u(v_0, v_1 & 31)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i64x2-unary" {
          // neg の欠落した生成コードは不合格。
          total += 1
          if !e2e_e55_generated_ok("E55-i64x2-unary", "@simd.i64x2_abs(v_0)\n") {
            detected += 1
          }
          // 実 API（1 引数）と違う 2 引数の abs も不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i64x2-unary", "@simd.i64x2_abs(v_0, v_1)\n@simd.i64x2_neg(v_1)\n",
            ) {
            detected += 1
          }
          // abs の結果を `.reinterpret_as_int64()` で i64 化した生成コードは不合格
          // （i64x2 演算の結果は V128 のまま）。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i64x2-unary", "@simd.i64x2_abs(v_0).reinterpret_as_int64()\n@simd.i64x2_neg(v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i64x2-addsub" {
          // sub が欠落した（add が 2 回）生成コードは不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i64x2-addsub", "@simd.i64x2_add(v_0, v_1)\n@simd.i64x2_add(v_1, v_2)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i64x2-mul" {
          // mul が add に化けた生成コードは不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i64x2-mul", "@simd.i64x2_add(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i64x2-shift-shl" {
          // 呼び出し側の `& 63` を付けた 1 回を含む 7 回は不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i64x2-shift-shl", "@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1 & 63)\n",
            ) {
            detected += 1
          }
          // 6 回（1 count 欠落）も不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i64x2-shift-shl", "@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1)\n@simd.i64x2_shl(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i64x2-shift-shr-s" {
          // 呼び出し側の `& 63` を付けた 1 回を含む 7 回は不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i64x2-shift-shr-s", "@simd.i64x2_shr_s(v_0, v_1)\n@simd.i64x2_shr_s(v_0, v_1)\n@simd.i64x2_shr_s(v_0, v_1)\n@simd.i64x2_shr_s(v_0, v_1)\n@simd.i64x2_shr_s(v_0, v_1)\n@simd.i64x2_shr_s(v_0, v_1)\n@simd.i64x2_shr_s(v_0, v_1 & 63)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E55-i64x2-shift-shr-u" {
          // 1 回が shr_s に化けた（s/u 取り違え）生成コードは不合格。
          total += 1
          if !e2e_e55_generated_ok(
              "E55-i64x2-shift-shr-u", "@simd.i64x2_shr_u(v_0, v_1)\n@simd.i64x2_shr_u(v_0, v_1)\n@simd.i64x2_shr_u(v_0, v_1)\n@simd.i64x2_shr_u(v_0, v_1)\n@simd.i64x2_shr_u(v_0, v_1)\n@simd.i64x2_shr_u(v_0, v_1)\n@simd.i64x2_shr_s(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        // (n) SIMD S4f: E56 の生成コード検査（実 API 名・引数数・呼び出し回数・
        // s/u と low/high の取り違え・1 入力/2 入力の取り違え・V128 のまま）が
        // 改ざんを検出できること。
        if c.id == "E56-narrow-i8x16" {
          // _u の欠落した生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-narrow-i8x16", "@simd.i8x16_narrow_i16x8_s(v_0, v_1)\n",
            ) {
            detected += 1
          }
          // 2 入力 API を 1 引数で呼ぶ生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-narrow-i8x16", "@simd.i8x16_narrow_i16x8_s(v_0)\n@simd.i8x16_narrow_i16x8_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E56-narrow-i16x8" {
          // 2 入力対のうち 1 組分しかない（呼び出し 1 回）生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-narrow-i16x8", "@simd.i16x8_narrow_i32x4_s(v_0, v_1)\n@simd.i16x8_narrow_i32x4_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
          // _s が _u に化けた（s/u 取り違え）生成コードは不合格。
          let swapped = "@simd.i16x8_narrow_i32x4_u(v_0, v_1)\n@simd.i16x8_narrow_i32x4_u(v_0, v_1)\n@simd.i16x8_narrow_i32x4_u(v_0, v_1)\n@simd.i16x8_narrow_i32x4_u(v_0, v_1)\n"
          total += 1
          if !e2e_e56_generated_ok("E56-narrow-i16x8", swapped) {
            detected += 1
          }
        }
        if c.id == "E56-extend-i16x8" {
          // high_u の欠落した生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extend-i16x8", "@simd.i16x8_extend_low_i8x16_s(v_0)\n@simd.i16x8_extend_high_i8x16_s(v_0)\n@simd.i16x8_extend_low_i8x16_u(v_0)\n",
            ) {
            detected += 1
          }
          // 1 入力 API を 2 引数で呼ぶ生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extend-i16x8", "@simd.i16x8_extend_low_i8x16_s(v_0, v_1)\n@simd.i16x8_extend_high_i8x16_s(v_0)\n@simd.i16x8_extend_low_i8x16_u(v_0)\n@simd.i16x8_extend_high_i8x16_u(v_0)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E56-extend-i32x4" {
          // high_u の欠落した生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extend-i32x4", "@simd.i32x4_extend_low_i16x8_s(v_0)\n@simd.i32x4_extend_high_i16x8_s(v_0)\n@simd.i32x4_extend_low_i16x8_u(v_0)\n",
            ) {
            detected += 1
          }
          // 結果を `.reinterpret_as_int()` で int 化した生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extend-i32x4", "@simd.i32x4_extend_low_i16x8_s(v_0).reinterpret_as_int()\n@simd.i32x4_extend_high_i16x8_s(v_0)\n@simd.i32x4_extend_low_i16x8_u(v_0)\n@simd.i32x4_extend_high_i16x8_u(v_0)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E56-extend-i64x2" {
          // high_s が high_u に化けた（s/u 取り違え）生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extend-i64x2", "@simd.i64x2_extend_low_i32x4_s(v_0)\n@simd.i64x2_extend_high_i32x4_u(v_0)\n@simd.i64x2_extend_low_i32x4_u(v_0)\n@simd.i64x2_extend_high_i32x4_u(v_0)\n",
            ) {
            detected += 1
          }
          // 結果を `.reinterpret_as_int64()` で i64 化した生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extend-i64x2", "@simd.i64x2_extend_low_i32x4_s(v_0)\n@simd.i64x2_extend_high_i32x4_s(v_0)\n@simd.i64x2_extend_low_i32x4_u(v_0).reinterpret_as_int64()\n@simd.i64x2_extend_high_i32x4_u(v_0)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E56-extmul-i16x8" {
          // high_u の欠落した生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extmul-i16x8", "@simd.i16x8_extmul_low_i8x16_s(v_0, v_1)\n@simd.i16x8_extmul_high_i8x16_s(v_0, v_1)\n@simd.i16x8_extmul_low_i8x16_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
          // 2 入力 API を 1 引数で呼ぶ生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extmul-i16x8", "@simd.i16x8_extmul_low_i8x16_s(v_0)\n@simd.i16x8_extmul_high_i8x16_s(v_0, v_1)\n@simd.i16x8_extmul_low_i8x16_u(v_0, v_1)\n@simd.i16x8_extmul_high_i8x16_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E56-extmul-i32x4" {
          // high_s が high_u に化けた（s/u 取り違え）生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extmul-i32x4", "@simd.i32x4_extmul_low_i16x8_s(v_0, v_1)\n@simd.i32x4_extmul_high_i16x8_u(v_0, v_1)\n@simd.i32x4_extmul_low_i16x8_u(v_0, v_1)\n@simd.i32x4_extmul_high_i16x8_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
          // 結果を `.reinterpret_as_int()` で int 化した生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extmul-i32x4", "@simd.i32x4_extmul_low_i16x8_s(v_0, v_1)\n@simd.i32x4_extmul_high_i16x8_s(v_0, v_1)\n@simd.i32x4_extmul_low_i16x8_u(v_0, v_1).reinterpret_as_int()\n@simd.i32x4_extmul_high_i16x8_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E56-extmul-i64x2" {
          // high_u の欠落した生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extmul-i64x2", "@simd.i64x2_extmul_low_i32x4_s(v_0, v_1)\n@simd.i64x2_extmul_high_i32x4_s(v_0, v_1)\n@simd.i64x2_extmul_low_i32x4_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
          // 2 入力 API を 1 引数で呼ぶ生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extmul-i64x2", "@simd.i64x2_extmul_low_i32x4_s(v_0)\n@simd.i64x2_extmul_high_i32x4_s(v_0, v_1)\n@simd.i64x2_extmul_low_i32x4_u(v_0, v_1)\n@simd.i64x2_extmul_high_i32x4_u(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E56-extadd-i16x8" {
          // _u の欠落した生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extadd-i16x8", "@simd.i16x8_extadd_pairwise_i8x16_s(v_0)\n",
            ) {
            detected += 1
          }
          // 1 入力 API を 2 引数で呼ぶ生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extadd-i16x8", "@simd.i16x8_extadd_pairwise_i8x16_s(v_0, v_1)\n@simd.i16x8_extadd_pairwise_i8x16_u(v_0)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E56-extadd-i32x4" {
          // _s が _u に化けた（s/u 取り違え）生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extadd-i32x4", "@simd.i32x4_extadd_pairwise_i16x8_u(v_0)\n@simd.i32x4_extadd_pairwise_i16x8_u(v_0)\n",
            ) {
            detected += 1
          }
          // 結果を `.reinterpret_as_int()` で int 化した生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-extadd-i32x4", "@simd.i32x4_extadd_pairwise_i16x8_s(v_0)\n@simd.i32x4_extadd_pairwise_i16x8_u(v_0).reinterpret_as_int()\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E56-dot-i16x8" {
          // 2 入力対のうち 1 回しかない生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-dot-i16x8", "@simd.i32x4_dot_i16x8_s(v_0, v_1)\n",
            ) {
            detected += 1
          }
          // 2 入力 API を 1 引数で呼ぶ生成コードは不合格。
          total += 1
          if !e2e_e56_generated_ok(
              "E56-dot-i16x8", "@simd.i32x4_dot_i16x8_s(v_0)\n@simd.i32x4_dot_i16x8_s(v_0, v_1)\n",
            ) {
            detected += 1
          }
        }
        // (o) SIMD S5a: E57 の生成コード検査（入れ子括弧引数・replace_lane の
        // (v, x, lane) 引数順・extract_lane の lane 分布・呼び出し回数・
        // `.` による型変換禁止）が改ざんを検出できること。
        if c.id == "E57-splat-lane-f32x4" {
          // 入れ子括弧を含む 1 引数 splat は 1 引数として解析される。
          total += 1
          if e2e_e57_calls_ok(
              "@simd.f32x4_splat(Float::reinterpret_from_int(1065353216))", "f32x4_splat",
              1, 1,
            ) {
            detected += 1
          }
          // 入れ子括弧を 2 引数と誤認する実装は不合格（期待 2 引数と照合）。
          total += 1
          if !e2e_e57_calls_ok(
              "@simd.f32x4_splat(Float::reinterpret_from_int(1065353216))", "f32x4_splat",
              2, 1,
            ) {
            detected += 1
          }
          // 呼び出し回数が不足した生成コードは不合格。
          total += 1
          if !e2e_e57_generated_ok(
              "E57-splat-lane-f32x4", "@simd.f32x4_splat(Float::reinterpret_from_int(1065353216))\n",
            ) {
            detected += 1
          }
          // replace_lane の引数順が (v, lane, x) に入れ替わった生成コードは不合格。
          total += 1
          if !e2e_e57_replace_lane_order_ok(
              "@simd.f32x4_replace_lane(v_0, 0, Float::reinterpret_from_int(1065353216))",
              "f32x4_replace_lane",
              ["0"],
              "Float::reinterpret_from_int(",
            ) {
            detected += 1
          }
          // 実 API 順 (v, x, lane) は合格する（対照）。
          total += 1
          if e2e_e57_replace_lane_order_ok(
              "@simd.f32x4_replace_lane(v_0, Float::reinterpret_from_int(1065353216), 0)",
              "f32x4_replace_lane",
              ["0"],
              "Float::reinterpret_from_int(",
            ) {
            detected += 1
          }
          // extract_lane の lane 即値分布が期待と違う生成コードは不合格。
          total += 1
          if !e2e_e57_lane_distribution_ok(
              "@simd.f32x4_extract_lane(v_0, 0)\n@simd.f32x4_extract_lane(v_0, 1)\n",
              "f32x4_extract_lane",
              [11, 12, 11, 11],
            ) {
            detected += 1
          }
          // extract_lane の結果を `.reinterpret_as_int()` で int 化した生成コード
          // は不合格（抽出結果は Float のまま）。
          total += 1
          if !e2e_e57_calls_ok(
              "@simd.f32x4_extract_lane(v_0, 0).reinterpret_as_int()", "f32x4_extract_lane",
              2, 1,
            ) {
            detected += 1
          }
        }
        if c.id == "E57-splat-lane-f64x2" {
          // f64x2.replace_lane の (v, x, lane) 引数順と f64 リテラル。
          total += 1
          if e2e_e57_replace_lane_order_ok(
              "@simd.f64x2_replace_lane(v_0, (4607182418800017408L).reinterpret_as_double(), 1)",
              "f64x2_replace_lane",
              ["1"],
              "reinterpret_as_double()",
            ) {
            detected += 1
          }
          // lane が 2（範囲外）の抽出呼び出しは期待分布と不一致で不合格。
          total += 1
          if !e2e_e57_lane_distribution_ok(
              "@simd.f64x2_extract_lane(v_0, 2)",
              "f64x2_extract_lane",
              [12, 13],
            ) {
            detected += 1
          }
        }
        if c.id == "E57-arith-f32x4" {
          // add の引数が 1 個（2 引数契約違反）の生成コードは不合格。
          total += 1
          if !e2e_e57_calls_ok("@simd.f32x4_add(v_0)", "f32x4_add", 2, 1) {
            detected += 1
          }
          // 呼び出し回数が期待より少ない生成コードは不合格。
          total += 1
          if !e2e_e57_generated_ok(
              "E57-arith-f32x4", "@simd.f32x4_abs(v_0)\n_w2m_neg_f32x4(v_0)\n@simd.f32x4_sqrt(v_0)\n@simd.f32x4_add(v_0, v_1)\n@simd.f32x4_sub(v_0, v_1)\n@simd.f32x4_mul(v_0, v_1)\n@simd.f32x4_div(v_0, v_1)\n",
            ) {
            detected += 1
          }
          // S6b: ヘルパ不要の既存 E57 ケースに `_w2m_quiet_` が生成されると不合格。
          total += 1
          if !e2e_s6b_generated_ok(
              "E57-arith-f32x4", "fn _w2m_quiet_f32x4(v : V128) -> V128 {\n  v\n}\n",
              "",
            ) {
            detected += 1
          }
        }
        if c.id == "E57-minmax-f64x2" {
          // pmax が pmin に化けた（呼び出し名の取り違え）生成コードは不合格。
          total += 1
          if !e2e_e57_calls_ok("@simd.f64x2_pmin(v_0, v_1)", "f64x2_pmax", 2, 4) {
            detected += 1
          }
          // S6b: pmin/pmax ヘルパの定義順・欠落・本体改ざんを検出できること。
          // pmax ヘルパ定義が欠けた生成コードは不合格。
          total += 1
          if !e2e_s6b_helper_defs_ok(
              "///|\nfn _w2m_quiet_f64x2(v : V128) -> V128 {\n}\n" +
              "///|\nfn _w2m_pmin_f64x2(a : V128, b : V128) -> V128 {\n}\n" +
              "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int {\n}\n",
              ["_w2m_quiet_f64x2", "_w2m_pmin_f64x2", "_w2m_pmax_f64x2"],
            ) {
            detected += 1
          }
          // pmin ヘルパの本体が bitselect ではなく quieting（v128_or_）なら不合格。
          total += 1
          if !e2e_s6b_pmin_body_ok(
              "fn _w2m_pmin_f64x2(a : V128, b : V128) -> V128 {\n" +
              "  let m = @simd.f64x2_lt(b, a)\n" +
              "  @simd.v128_or_(b, m)\n}\n",
              "_w2m_pmin_f64x2",
              "f64x2_lt",
            ) {
            detected += 1
          }
          // 正しい pmin ヘルパ本体は合格（対照）。
          total += 1
          if e2e_s6b_pmin_body_ok(
              "fn _w2m_pmin_f64x2(a : V128, b : V128) -> V128 {\n" +
              "  let m = @simd.f64x2_lt(b, a)\n" +
              "  @simd.v128_bitselect(b, a, m)\n}\n",
              "_w2m_pmin_f64x2",
              "f64x2_lt",
            ) {
            detected += 1
          }
        }
        if c.id == "E57-rounding-f32x4" {
          // nearest が ceil に化けた生成コードは不合格。
          total += 1
          if !e2e_e57_calls_ok("@simd.f32x4_ceil(v_0)", "f32x4_nearest", 1, 5) {
            detected += 1
          }
        }
        // (p) SIMD S5b: E58 の生成コード契約（実 API 名・引数数・呼び出し回数・
        // 比較/変換結果の int 化禁止）が改ざんを検出できること。
        if c.id == "E58-cmp-f32x4" {
          // 全 API が期待回数・引数数で揃った合成ソースは合格する（対照）。
          total += 1
          if e2e_e58_generated_ok(
              "E58-cmp-f32x4",
              e2e_e58_synth_src("E58-cmp-f32x4", ""),
            ) {
            detected += 1
          }
          // f32x4.ge の呼び出しが丸ごと欠けた生成コードは不合格。
          total += 1
          if !e2e_e58_generated_ok(
              "E58-cmp-f32x4",
              e2e_e58_synth_src("E58-cmp-f32x4", "f32x4_ge"),
            ) {
            detected += 1
          }
          // 比較結果を `.reinterpret_as_int()` で int 化した生成コードは不合格。
          total += 1
          if !e2e_e57_calls_ok(
              "@simd.f32x4_eq(v_0, v_1).reinterpret_as_int()", "f32x4_eq", 2, 1,
            ) {
            detected += 1
          }
          // 実 API（2 引数）と違う 1 引数の比較呼び出しは不合格。
          total += 1
          if !e2e_e57_calls_ok("@simd.f32x4_eq(v_0)", "f32x4_eq", 2, 1) {
            detected += 1
          }
        }
        if c.id == "E58-cmp-f64x2" {
          // f64x2.lt が f64x2.gt に化けた（名前取り違え）生成コードは不合格。
          total += 1
          if !e2e_e57_calls_ok("@simd.f64x2_gt(v_0, v_1)", "f64x2_lt", 2, 1) {
            detected += 1
          }
        }
        if c.id == "E58-demote-f64x2" {
          // demote が promote に化けた生成コードは不合格。
          total += 1
          if !e2e_e57_calls_ok(
              "@simd.f64x2_promote_low_f32x4(v_0)", "f32x4_demote_f64x2_zero", 1,
              1,
            ) {
            detected += 1
          }
          // demote の引数が 2 個（1 引数契約違反）は不合格。
          total += 1
          if !e2e_e57_calls_ok(
              "@simd.f32x4_demote_f64x2_zero(v_0, v_1)", "f32x4_demote_f64x2_zero",
              1, 1,
            ) {
            detected += 1
          }
        }
        if c.id == "E58-convert-f32x4" {
          // convert_i32x4_u が convert_i32x4_s に化けた生成コードは不合格。
          total += 1
          if !e2e_e57_calls_ok(
              "@simd.f32x4_convert_i32x4_s(v_0)", "f32x4_convert_i32x4_u", 1, 1,
            ) {
            detected += 1
          }
        }
        if c.id == "E58-trunc-sat-f32x4" {
          // trunc_sat_f32x4_u が _s に化けた生成コードは不合格。
          total += 1
          if !e2e_e57_calls_ok(
              "@simd.i32x4_trunc_sat_f32x4_s(v_0)", "i32x4_trunc_sat_f32x4_u", 1,
              1,
            ) {
            detected += 1
          }
          // extract_lane の呼び出しが期待回数より少ない生成コードは不合格。
          total += 1
          if !e2e_e58_generated_ok(
              "E58-trunc-sat-f32x4",
              e2e_e58_synth_src("E58-trunc-sat-f32x4", "i32x4_extract_lane"),
            ) {
            detected += 1
          }
        }
        if c.id == "E58-trunc-sat-f64x2" {
          // _u_zero が _s_zero に化けた生成コードは不合格。
          total += 1
          if !e2e_e57_calls_ok(
              "@simd.i32x4_trunc_sat_f64x2_s_zero(v_0)", "i32x4_trunc_sat_f64x2_u_zero",
              1, 1,
            ) {
            detected += 1
          }
        }
        // (q) Phase 7-global: E59 の生成コード契約（global の読み書き順序・
        // 未使用 get の DCE・f32/f64 のビット保持初期化・v128 の `@simd`
        // 初期化と import・global export）が改ざんを検出できること。
        if c.id == "E59-scalar-set-order" {
          let funcs = "  rt.g_0 = v_3\n  rt.g_1 = v_10\n  rt.g_2 = v_24\n  rt.g_3 = v_30\n"
          let boot = "  rt.g_0 = 10\n  rt.g_1 = -3L\n" +
            "  rt.g_2 = Float::reinterpret_from_int(1069547520)\n" +
            "  rt.g_3 = (-4610560118520545280L).reinterpret_as_double()\n" +
            "  rt.g_4 = 99\n"
          // 正しい生成コードは合格（対照）。
          total += 1
          if e2e_e59_generated_ok("E59-scalar-set-order", funcs, boot, "", "") {
            detected += 1
          }
          // 未使用 get（g4）が DCE されず残ると不合格。
          total += 1
          if !e2e_e59_generated_ok(
              "E59-scalar-set-order",
              funcs + "  let v_x = rt.g_4\n",
              boot,
              "",
              "",
            ) {
            detected += 1
          }
          // boot の初期化値が 1 違うと不合格。
          total += 1
          if !e2e_e59_generated_ok(
              "E59-scalar-set-order",
              funcs,
              "  rt.g_0 = 11\n" +
              boot.unsafe_substring(
                start=boot.find("  rt.g_1").unwrap(),
                end=boot.length(),
              ),
              "",
              "",
            ) {
            detected += 1
          }
        }
        if c.id == "E59-scalar-bits" {
          let funcs = "Float::reinterpret_from_int(2143289635) " +
            "(1L).reinterpret_as_double()"
          let boot = "  rt.g_0 = Float::reinterpret_from_int(2143363909)\n" +
            "  rt.g_1 = (9221120237041095220L).reinterpret_as_double()\n" +
            "  rt.g_2 = Float::reinterpret_from_int(-2147483648)\n" +
            "  rt.g_3 = (-9223372036854775808L).reinterpret_as_double()\n"
          total += 1
          if e2e_e59_generated_ok("E59-scalar-bits", funcs, boot, "", "") {
            detected += 1
          }
          // f32 初期化の NaN payload が 1 違うと不合格。
          total += 1
          if !e2e_e59_generated_ok(
              "E59-scalar-bits",
              funcs,
              "  rt.g_0 = Float::reinterpret_from_int(2143363910)\n" +
              boot.unsafe_substring(
                start=boot.find("  rt.g_1").unwrap(),
                end=boot.length(),
              ),
              "",
              "",
            ) {
            detected += 1
          }
          // set 側の f32 定数ビットが 1 違うと不合格。
          total += 1
          if !e2e_e59_generated_ok(
              "E59-scalar-bits", "Float::reinterpret_from_int(2143289636) (1L).reinterpret_as_double()",
              boot, "", "",
            ) {
            detected += 1
          }
        }
        if c.id == "E59-v128-set-roundtrip" {
          let funcs = "  rt.g_0 = v_4\n  rt.g_1 = v_7\n  rt.g_0 = v_10\n" +
            "@simd.v128_xor(v_5, v_6)\n"
          let boot = "  rt.g_0 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
            "  rt.g_1 = @simd.i32x4_const(0x00000005, 0x00000006, 0x00000007, 0x00000008)\n" +
            "  rt.g_2 = @simd.i32x4_const(0x00010000, 0x00020000, 0x00030000, 0x00040000)\n"
          let pkg = "  \"moonbitlang/core/simd\" @simd,\n"
          let module_src = "pub fn Module::g(self : Module) -> V128 {\n  self.rt.g_0\n}\n"
          total += 1
          if e2e_e59_generated_ok(
              "E59-v128-set-roundtrip", funcs, boot, pkg, module_src,
            ) {
            detected += 1
          }
          // global.set が 1 つ消えた生成コードは不合格。
          total += 1
          if !e2e_e59_generated_ok(
              "E59-v128-set-roundtrip", "  rt.g_0 = v_4\n  rt.g_1 = v_7\n", boot,
              pkg, module_src,
            ) {
            detected += 1
          }
          // chunk に @simd import が無いと不合格。
          total += 1
          if !e2e_e59_generated_ok(
              "E59-v128-set-roundtrip", funcs, boot, "", module_src,
            ) {
            detected += 1
          }
          // global export の型が V128 でないと不合格。
          total += 1
          if !e2e_e59_generated_ok(
              "E59-v128-set-roundtrip", funcs, boot, pkg, "pub fn Module::g(self : Module) -> Int {\n  self.rt.g_0\n}\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E59-v128-dce-order" {
          let boot = "  rt.g_1 = @simd.i32x4_const(0xdeadbeef, 0x00000001, 0x00000002, 0x00000003)\n"
          let pkg = "  \"moonbitlang/core/simd\" @simd,\n"
          let good = "  let v_3 = @simd.i32x4_const(0x00000009, 0x00000009, 0x00000009, 0x00000009)\n" +
            "  rt.g_0 = v_3\n" +
            "  let v_4 = @simd.i32x4_const(0x00000008, 0x00000008, 0x00000008, 0x00000008)\n" +
            "  rt.g_0 = v_4\n" +
            "  let v_5 = rt.g_0\n"
          total += 1
          if e2e_e59_generated_ok("E59-v128-dce-order", good, boot, pkg, "") {
            detected += 1
          }
          // 未使用 get の rt.g_1 が残ると不合格。
          total += 1
          if !e2e_e59_generated_ok(
              "E59-v128-dce-order",
              good + "  let v_x = rt.g_1\n",
              boot,
              pkg,
              "",
            ) {
            detected += 1
          }
          // set の順序が入れ替わると不合格。
          let swapped = "  let v_3 = @simd.i32x4_const(0x00000008, 0x00000008, 0x00000008, 0x00000008)\n" +
            "  rt.g_0 = v_3\n" +
            "  let v_4 = @simd.i32x4_const(0x00000009, 0x00000009, 0x00000009, 0x00000009)\n" +
            "  rt.g_0 = v_4\n" +
            "  let v_5 = rt.g_0\n"
          total += 1
          if !e2e_e59_generated_ok("E59-v128-dce-order", swapped, boot, pkg, "") {
            detected += 1
          }
        }
        // (r) SIMD S6b: E60 の quieting ヘルパ契約（対象演算のラップ・ヘルパ定義数・
        // ヘルパ本体の quiet bit 定数・pmin/pmax の非ラップと非生成）が改ざんを
        // 検出できること。
        if c.id == "E60-quiet-f32x4" {
          // 包まれていない @simd.f32x4_min は不合格。
          total += 1
          if !e2e_s6b_wrap_ok(
              "@simd.f32x4_min(v_0, v_1)", "f32x4_min", "_w2m_quiet_f32x4", 1,
            ) {
            detected += 1
          }
          // 正しいラップ形は合格（対照）。
          total += 1
          if e2e_s6b_wrap_ok(
              "_w2m_quiet_f32x4(@simd.f32x4_min(v_0, v_1))", "f32x4_min", "_w2m_quiet_f32x4",
              1,
            ) {
            detected += 1
          }
          // ヘルパ呼び出し回数が期待より少ない生成コードは不合格。
          total += 1
          if !e2e_s6b_helper_ok(
              "fn _w2m_quiet_f32x4(v : V128) -> V128 {\n  @simd.v128_or_(v, v)\n}\n" +
              "  let v_2 = _w2m_quiet_f32x4(@simd.f32x4_min(v_0, v_1))\n",
              "_w2m_quiet_f32x4",
              1,
              2,
            ) {
            detected += 1
          }
          // ヘルパ定義の重複は不合格。
          total += 1
          if !e2e_s6b_helper_ok(
              "fn _w2m_quiet_f32x4(v : V128) -> V128 {\n}\n" +
              "fn _w2m_quiet_f32x4(v : V128) -> V128 {\n}\n" +
              "  let v_2 = _w2m_quiet_f32x4(@simd.f32x4_min(v_0, v_1))\n",
              "_w2m_quiet_f32x4",
              1,
              1,
            ) {
            detected += 1
          }
          // ヘルパ本体の quiet bit 定数が抜けた生成コードは不合格。
          total += 1
          if !e2e_s6b_helper_body_ok(
              "fn _w2m_quiet_f32x4(v : V128) -> V128 {\n  @simd.v128_or_(v, q)\n}\n",
              "_w2m_quiet_f32x4", "0x00400000",
            ) {
            detected += 1
          }
        }
        if c.id == "E60-quiet-f64x2" {
          // f64 ヘルパの quiet bit 定数取り違え（f32 の 0x00400000）は不合格。
          total += 1
          if !e2e_s6b_helper_body_ok(
              "fn _w2m_quiet_f64x2(v : V128) -> V128 {\n  @simd.v128_or_(v, q)\n}\n",
              "_w2m_quiet_f64x2", "0x0008000000000000",
            ) {
            detected += 1
          }
          // f64 演算を f32 ヘルパで包んだ生成コードは不合格。
          total += 1
          if !e2e_s6b_wrap_ok(
              "_w2m_quiet_f32x4(@simd.f64x2_ceil(v_0))", "f64x2_ceil", "_w2m_quiet_f64x2",
              1,
            ) {
            detected += 1
          }
        }
        if c.id == "E60-pminpmax-f32x4" {
          // S6b: pmin/pmax の比較 + bitselect ヘルパ契約が改ざんを検出できること。
          // 旧形の `@simd.f32x4_pmin(...)` 呼び出しが残る生成コードは不合格。
          total += 1
          if !e2e_s6b_unwrapped_ok(
              "@simd.f32x4_pmin(v_0, v_1)", "f32x4_pmin", 0,
            ) {
            detected += 1
          }
          // `@simd.f32x4_pmin` を含まないヘルパ呼び出し形は合格（対照）。
          total += 1
          if e2e_s6b_unwrapped_ok("_w2m_pmin_f32x4(v_0, v_1)", "f32x4_pmin", 0) {
            detected += 1
          }
          // ヘルパ定義の重複は不合格。
          total += 1
          if !e2e_s6b_fn_ok(
              "fn _w2m_pmin_f32x4(a : V128, b : V128) -> V128 {\n}\n" +
              "fn _w2m_pmin_f32x4(a : V128, b : V128) -> V128 {\n}\n" +
              "  let v_2 = _w2m_pmin_f32x4(v_0, v_1)\n",
              "_w2m_pmin_f32x4",
              1,
              1,
            ) {
            detected += 1
          }
          // pmin ヘルパの比較引数順が (a, b) に入れ替わった生成コードは不合格。
          total += 1
          if !e2e_s6b_pmin_body_ok(
              "fn _w2m_pmin_f32x4(a : V128, b : V128) -> V128 {\n" +
              "  let m = @simd.f32x4_lt(a, b)\n" +
              "  @simd.v128_bitselect(b, a, m)\n}\n",
              "_w2m_pmin_f32x4",
              "f32x4_lt",
            ) {
            detected += 1
          }
        }
        if c.id == "E60-pminpmax-f64x2" {
          // pmin/pmax のみの chunk に quieting ヘルパが生成されると不合格。
          total += 1
          if !e2e_s6b_generated_ok(
              "E60-pminpmax-f64x2", "///|\nfn _w2m_quiet_f64x2(v : V128) -> V128 {\n  v\n}\n",
              "  \"moonbitlang/core/simd\" @simd,\n",
            ) {
            detected += 1
          }
        }
        // (r) Phase 7-call / Phase 12 (P10-5): E61 の生成コード契約（直接呼び出しの
        // `f_N(rt, ` 形・callee index/回数・0 結果の式文・未使用結果の
        // `let _ =`）が改ざんを検出できること。
        if c.id == "E61-call-recursion" {
          // 正しい呼び出し列は合格（対照）。f_0/f_1/f_2 が各 2 回。
          let good = "  let v_0 = f_0(rt, v_1)\n" +
            "  let v_1 = f_2(rt, v_2)\n" +
            "  let v_2 = f_1(rt, v_3)\n" +
            "  f_0(rt, v_4)\n" +
            "  f_1(rt, v_5)\n" +
            "  f_2(rt, v_6)\n"
          total += 1
          if e2e_e61_generated_ok("E61-call-recursion", good) {
            detected += 1
          }
          // 呼び出し 1 個の欠落は不合格。
          total += 1
          if !e2e_e61_generated_ok(
              "E61-call-recursion",
              "  let v_0 = f_0(rt, v_1)\n" +
              "  let v_1 = f_2(rt, v_2)\n" +
              "  let v_2 = f_1(rt, v_3)\n" +
              "  f_0(rt, v_4)\n" +
              "  f_1(rt, v_5)\n",
            ) {
            detected += 1
          }
          // callee index の取り違え（is_odd の f_2 → f_0）は不合格。
          total += 1
          if !e2e_e61_generated_ok(
              "E61-call-recursion",
              "  let v_0 = f_0(rt, v_1)\n" +
              "  let v_1 = f_2(rt, v_2)\n" +
              "  let v_2 = f_1(rt, v_3)\n" +
              "  f_0(rt, v_4)\n" +
              "  f_1(rt, v_5)\n" +
              "  f_0(rt, v_6)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E61-call-void-order" {
          let good = "  f_0(rt, v_0)\n" +
            "  f_0(rt, v_1)\n" +
            "  f_1(rt, v_2)\n" +
            "  f_1(rt, v_3)\n"
          total += 1
          if e2e_e61_generated_ok("E61-call-void-order", good) {
            detected += 1
          }
          // 0 結果呼び出しを `let` で束縛した生成コードは不合格。
          total += 1
          if !e2e_e61_generated_ok(
              "E61-call-void-order",
              "  let v_x = f_0(rt, v_0)\n" +
              "  f_0(rt, v_1)\n" +
              "  f_1(rt, v_2)\n" +
              "  f_1(rt, v_3)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E61-call-unused-result" {
          let good = "  let _ = f_0(rt, v_0)\n" + "  let _ = f_0(rt, v_1)\n"
          total += 1
          if e2e_e61_generated_ok("E61-call-unused-result", good) {
            detected += 1
          }
          // 未使用結果を式文だけにして副作用を落とした生成コードは不合格
          // （`let _ =` が無い）。
          total += 1
          if !e2e_e61_generated_ok(
              "E61-call-unused-result",
              "  f_0(rt, v_0)\n" + "  f_0(rt, v_1)\n",
            ) {
            detected += 1
          }
          // 呼び出し 1 個の欠落は不合格。
          total += 1
          if !e2e_e61_generated_ok(
              "E61-call-unused-result", "  let _ = f_0(rt, v_0)\n",
            ) {
            detected += 1
          }
        }
        if c.id == "E61-call-arg-order" {
          // 引数が左から右の順（v_3, v_6）で渡る呼び出しは合格（対照）。
          total += 1
          if e2e_e61_generated_ok(
              "E61-call-arg-order", "  let v_7 = f_0(rt, v_3, v_6)\n",
            ) {
            detected += 1
          }
          // 引数順を入れ替えた呼び出しは不合格。
          total += 1
          if !e2e_e61_generated_ok(
              "E61-call-arg-order", "  let v_7 = f_0(rt, v_6, v_3)\n",
            ) {
            detected += 1
          }
          // 引数 1 個の欠落は不合格。
          total += 1
          if !e2e_e61_generated_ok(
              "E61-call-arg-order", "  let v_7 = f_0(rt, v_3)\n",
            ) {
            detected += 1
          }
        }
        // (s) Phase 7-indirect: E62 の call_indirect 生成コード契約（明示 bounds
        // check・`rt.table_get`・未初期化/型不一致 abort 文言・`rt.func_packed`・
        // `fn_sig` 呼び出し・table/sig 集計・guard 順序・引数順）が改ざんを
        // 検出できること。
        if c.id == "E62-indirect-arg-order" {
          let good = e2e_e62_site_src(0, 0, "v_17", "v_18", "v_15, v_16")
          total += 1
          if e2e_e62_generated_ok("E62-indirect-arg-order", good) {
            detected += 1
          }
          // 引数順を入れ替えた生成コードは不合格。
          total += 1
          if !e2e_e62_generated_ok(
              "E62-indirect-arg-order",
              e2e_e62_site_src(0, 0, "v_17", "v_18", "v_16, v_15"),
            ) {
            detected += 1
          }
          // sig_id の取り違えは不合格。
          total += 1
          if !e2e_e62_generated_ok(
              "E62-indirect-arg-order",
              e2e_e62_site_src(0, 1, "v_17", "v_18", "v_15, v_16"),
            ) {
            detected += 1
          }
          // table index の取り違えは不合格。
          total += 1
          if !e2e_e62_generated_ok(
              "E62-indirect-arg-order",
              e2e_e62_site_src(1, 0, "v_17", "v_18", "v_15, v_16"),
            ) {
            detected += 1
          }
        }
        if c.id == "E62-indirect-v128" {
          let good = e2e_e62_site_src(0, 0, "v_18", "v_19", "v_14, v_15") +
            e2e_e62_site_src(1, 1, "v_47", "v_48", "v_44") +
            e2e_e62_site_src(1, 1, "v_79", "v_80", "v_76")
          total += 1
          if e2e_e62_generated_ok("E62-indirect-v128", good) {
            detected += 1
          }
          // 3 サイト目（table 1 の 2 回目）の欠落は不合格。
          total += 1
          if !e2e_e62_generated_ok(
              "E62-indirect-v128",
              e2e_e62_site_src(0, 0, "v_18", "v_19", "v_14, v_15") +
              e2e_e62_site_src(1, 1, "v_47", "v_48", "v_44"),
            ) {
            detected += 1
          }
          // table 1 のサイトを table 0 へ取り違えた生成コードは不合格。
          total += 1
          if !e2e_e62_generated_ok(
              "E62-indirect-v128",
              e2e_e62_site_src(0, 0, "v_18", "v_19", "v_14, v_15") +
              e2e_e62_site_src(0, 1, "v_47", "v_48", "v_44") +
              e2e_e62_site_src(1, 1, "v_79", "v_80", "v_76"),
            ) {
            detected += 1
          }
        }
        if c.id == "E62-indirect-trap-mismatch" {
          let good = e2e_e62_site_src(0, 1, "v_1", "v_2", "p_0")
          total += 1
          if e2e_e62_generated_ok("E62-indirect-trap-mismatch", good) {
            detected += 1
          }
          // 型不一致の sig_id を 0 に化けさせた生成コードは不合格。
          total += 1
          if !e2e_e62_generated_ok(
              "E62-indirect-trap-mismatch",
              e2e_e62_site_src(0, 0, "v_1", "v_2", "p_0"),
            ) {
            detected += 1
          }
          // bounds check を消した生成コードは不合格（"if false" で代用）。
          total += 1
          let no_bounds = "  if false {\n" +
            "    abort(\"wasm trap: out of bounds table access\")\n" +
            "  } else {\n  }\n" +
            "  let _ci_fidx = rt.table_get(0, v_1)\n" +
            "  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n" +
            "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
            "  if (_ci_p >> 20) != 1 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n" +
            "  let v_2 = (rt.fn_sig_1[_ci_p & 1048575])(rt, p_0)\n"
          if !e2e_e62_generated_ok("E62-indirect-trap-mismatch", no_bounds) {
            detected += 1
          }
          // 未初期化 abort を消した生成コードは不合格。
          total += 1
          let no_uninit = "  if v_1.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
            "    abort(\"wasm trap: out of bounds table access\")\n" +
            "  } else {\n  }\n" +
            "  let _ci_fidx = rt.table_get(0, v_1)\n" +
            "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
            "  if (_ci_p >> 20) != 1 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n" +
            "  let v_2 = (rt.fn_sig_1[_ci_p & 1048575])(rt, p_0)\n"
          if !e2e_e62_generated_ok("E62-indirect-trap-mismatch", no_uninit) {
            detected += 1
          }
        }
        if c.id == "E62-indirect-trap-oob" {
          // 正常な site（bounds check あり）は合格（対照）。
          let good = e2e_e62_site_src(0, 0, "p_0", "v_1", "")
          total += 1
          if e2e_e62_generated_ok("E62-indirect-trap-oob", good) {
            detected += 1
          }
          // `func_packed` の参照 index を化けさせた生成コードは不合格。
          total += 1
          let bad_packed = "  if p_0.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
            "    abort(\"wasm trap: out of bounds table access\")\n" +
            "  } else {\n  }\n" +
            "  let _ci_fidx = rt.table_get(0, p_0)\n" +
            "  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n" +
            "  let _ci_p = rt.func_packed[0]\n" +
            "  if (_ci_p >> 20) != 0 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n" +
            "  let v_1 = (rt.fn_sig_0[_ci_p & 1048575])(rt)\n"
          if !e2e_e62_generated_ok("E62-indirect-trap-oob", bad_packed) {
            detected += 1
          }
        }
        // (t) SIMD S7b: E63 の v128 メモリデータ束縛契約（call-free は immutable
        // 束縛のみ、call/grow は mutable 束縛 + call 直後の再読込）が改ざんを
        // 検出できること。
        if c.id == "E63-callfree-loop-v128" {
          let good_loop = "  let _w2m_mem_data = rt.mem.data\n" +
            "  let v_0 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_1, 0)))\n" +
            "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_2, 0)), v_3)\n" +
            "  while true {\n"
          total += 1
          if e2e_e63_generated_ok("E63-callfree-loop-v128", good_loop) {
            detected += 1
          }
          // mutable 束縛に化けた call-free ループは不合格。
          total += 1
          let bad_mut_loop = "  let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data\n" +
            "  let v_0 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_1, 0)))\n" +
            "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_2, 0)), v_3)\n" +
            "  while true {\n"
          if !e2e_e63_generated_ok("E63-callfree-loop-v128", bad_mut_loop) {
            detected += 1
          }
          // call-free なのに再読込を出したループは不合格。
          total += 1
          let bad_reload_loop = good_loop + "  _w2m_mem_data = rt.mem.data\n"
          if !e2e_e63_generated_ok("E63-callfree-loop-v128", bad_reload_loop) {
            detected += 1
          }
          // 束縛を使わず `rt.mem.data` を直接埋め込む v128.load は不合格。
          total += 1
          let bad_direct_loop = "  let _w2m_mem_data = rt.mem.data\n" +
            "  let v_0 = @simd.v128_load(rt.mem.data, rt.mem.check_v128(@rt.mem_addr(v_1, 0)))\n" +
            "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_2, 0)), v_3)\n" +
            "  while true {\n"
          if !e2e_e63_generated_ok("E63-callfree-loop-v128", bad_direct_loop) {
            detected += 1
          }
        }
        if c.id == "E63-grow-call-v128" {
          let good_grow = "  let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data\n" +
            "  let v_1 = f_0(rt, v_0)\n" +
            "  _w2m_mem_data = rt.mem.data\n" +
            "  let v_2 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_3, 65536)))\n" +
            "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_3, 65536)), v_2)\n" +
            "  rt.mem.grow(v_0)\n"
          total += 1
          if e2e_e63_generated_ok("E63-grow-call-v128", good_grow) {
            detected += 1
          }
          // call 直後の再読込を消した生成コードは不合格。
          total += 1
          let bad_no_reload = "  let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data\n" +
            "  let v_1 = f_0(rt, v_0)\n" +
            "  let v_2 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_3, 65536)))\n" +
            "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_3, 65536)), v_2)\n" +
            "  rt.mem.grow(v_0)\n"
          if !e2e_e63_generated_ok("E63-grow-call-v128", bad_no_reload) {
            detected += 1
          }
          // mutable 束縛（`let mut`）の欠落は不合格。
          total += 1
          let bad_no_mut = "  let _w2m_mem_data = rt.mem.data\n" +
            "  let v_1 = f_0(rt, v_0)\n" +
            "  _w2m_mem_data = rt.mem.data\n" +
            "  let v_2 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_3, 65536)))\n" +
            "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_3, 65536)), v_2)\n" +
            "  rt.mem.grow(v_0)\n"
          if !e2e_e63_generated_ok("E63-grow-call-v128", bad_no_mut) {
            detected += 1
          }
          // v128.store が `rt.mem.data` を直接参照する生成コードは不合格。
          total += 1
          let bad_direct_grow = "  let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data\n" +
            "  let v_1 = f_0(rt, v_0)\n" +
            "  _w2m_mem_data = rt.mem.data\n" +
            "  let v_2 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_3, 65536)))\n" +
            "  @simd.v128_store(rt.mem.data, rt.mem.check_v128(@rt.mem_addr(v_3, 65536)), v_2)\n" +
            "  rt.mem.grow(v_0)\n"
          if !e2e_e63_generated_ok("E63-grow-call-v128", bad_direct_grow) {
            detected += 1
          }
        }
        if c.id == "E63-indirect-grow-v128" {
          // Step 4: promotion 後の生成コードは直接 call（then 枝）と
          // call_indirect fallback（else 枝）の両方を持ち、それぞれの直後に
          // 再読込が入る。
          let good_indirect = "  let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data\n" +
            "  let v_1 = f_0(rt, v_0)\n" +
            "  _w2m_mem_data = rt.mem.data\n" +
            "  let _ci_fidx = rt.table_get(0, v_0)\n" +
            "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
            "  let v_2 = (rt.fn_sig_0[_ci_p & 1048575])(rt, v_0)\n" +
            "  _w2m_mem_data = rt.mem.data\n" +
            "  let v_3 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_4, 0)))\n" +
            "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_4, 65536)), v_3)\n" +
            "  rt.mem.grow(v_0)\n"
          total += 1
          if e2e_e63_generated_ok("E63-indirect-grow-v128", good_indirect) {
            detected += 1
          }
          // call_indirect の table_get 欠落は不合格。
          total += 1
          let bad_indirect = "  let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data\n" +
            "  let v_1 = f_0(rt, v_0)\n" +
            "  _w2m_mem_data = rt.mem.data\n" +
            "  let _ci_fidx = 0\n" +
            "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
            "  let v_2 = (rt.fn_sig_0[_ci_p & 1048575])(rt, v_0)\n" +
            "  _w2m_mem_data = rt.mem.data\n" +
            "  let v_3 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_4, 0)))\n" +
            "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_4, 65536)), v_3)\n" +
            "  rt.mem.grow(v_0)\n"
          if !e2e_e63_generated_ok("E63-indirect-grow-v128", bad_indirect) {
            detected += 1
          }
        }
      }
    }
  }
  (detected, total)
}

///|
fn main {
  let opts = match e2e_parse_options(@env.args()) {
    Ok(o) => o
    Err(e) => {
      println("error: \{e}")
      e2e_print_usage()
      @env.exit(2)
    }
  }
  if opts.show_help {
    e2e_print_usage()
    return
  }
  println(
    "ssa_e2e: oracle=\{opts.oracle} work_root=\{opts.work_root} moon=\{opts.moon_bin}",
  )
  let cases = e2e_cases()
  let outcomes : Array[CaseOutcome] = []
  for c in cases {
    let o = e2e_run_case(c, opts)
    outcomes.push(o)
    if o.passed {
      println("PASS \{o.id} (\{o.cells_passed}/\{o.cells} cells): \{o.title}")
    } else {
      println("FAIL \{o.id}: \{o.title}")
      for f in o.failures {
        println("  - \{f}")
      }
    }
  }
  // Phase 5: 簡約 ON/OFF/オラクルの 3 者比較ケース
  let simplify_cases = e2e_simplify_cases()
  let simplify_outcomes : Array[SimplifyOutcome] = []
  for c in simplify_cases {
    let o = e2e_run_simplify_case(c, opts)
    simplify_outcomes.push(o)
    if o.passed {
      println("PASS \{o.id} (\{o.cells_passed}/\{o.cells} cells): \{o.title}")
    } else {
      println("FAIL \{o.id}: \{o.title}")
      for f in o.failures {
        println("  - \{f}")
      }
    }
  }
  // サマリ
  let mut passed = 0
  let mut cells = 0
  let mut cells_passed = 0
  let fixtures : Map[String, Bool] = Map([])
  for o in outcomes {
    if o.passed {
      passed += 1
    }
    cells += o.cells
    cells_passed += o.cells_passed
    fixtures[o.fixture] = true
  }
  for o in simplify_outcomes {
    if o.passed {
      passed += 1
    }
    cells += o.cells
    cells_passed += o.cells_passed
    fixtures[o.fixture] = true
  }
  let total_cases = outcomes.length() + simplify_outcomes.length()
  let failed = total_cases - passed
  if simplify_cases.length() > 0 {
    println(
      "ssa_e2e simplify: cases=\{simplify_outcomes.length()} " +
      "applied=[\{e2e_format_reasons(e2e_simplify_applied_totals(simplify_outcomes))}] " +
      "rejected=[\{e2e_format_reasons(e2e_simplify_rejected_totals(simplify_outcomes))}]",
    )
  }
  let (sc_detected, sc_total) = if opts.self_check {
    let r = e2e_self_check(cases, outcomes)
    let s = e2e_self_check_simplify(simplify_cases, simplify_outcomes)
    println("self_check: \{r.0 + s.0}/\{r.1 + s.1} tampered cases detected")
    (r.0 + s.0, r.1 + s.1)
  } else {
    println("self_check: skipped (use --self-check)")
    (0, 0)
  }
  println(
    "ssa_e2e: cases=\{total_cases} fixtures=\{fixtures.length()} passed=\{passed} failed=\{failed} cells=\{cells_passed}/\{cells}",
  )
  let self_check_ok = if opts.self_check {
    sc_detected == sc_total && sc_total > 0
  } else {
    true
  }
  if failed > 0 || !self_check_ok {
    @env.exit(1)
  }
}
