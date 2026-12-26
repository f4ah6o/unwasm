// Whitebox tests run within the package scope.
// Use them to validate internal helpers or invariants.
// Keep them focused; public behavior belongs in `_test.mbt`.

///|
/// テスト補助: 生成ファイル一覧からパス末尾で内容を引く。
fn emitter_wb_file(files : Array[GeneratedFile], suffix : String) -> String? {
  for f in files {
    if f.path.has_suffix(suffix) {
      return Some(f.content)
    }
  }
  None
}

///|
/// Phase 7-global: `eval_const_expr_mbt` の scalar 初期化式は従来どおり。
test "emitter: eval_const_expr_mbt scalar initializers are unchanged" {
  assert_eq(eval_const_expr_mbt([I32Const(7)], I32), "7")
  assert_eq(eval_const_expr_mbt([I32Const(-1)], I32), "-1")
  assert_eq(eval_const_expr_mbt([I64Const(-2L)], I64), "-2L")
  assert_eq(
    eval_const_expr_mbt([F32Const(1.5)], F32),
    "Float::reinterpret_from_int(1069547520)",
  )
  assert_eq(
    eval_const_expr_mbt([F64Const(-2.25)], F64),
    "(-4611123068473966592L).reinterpret_as_double()",
  )
  assert_eq(eval_const_expr_mbt([RefNull(FuncRef)], FuncRef), "-1")
  assert_eq(eval_const_expr_mbt([RefFunc(3)], FuncRef), "3")
  assert_eq(eval_const_expr_mbt([GlobalGet(2)], I32), "rt.g_2")
  // 未対応の初期化式は型のゼロ値へフォールバックする（既存挙動）。
  assert_eq(eval_const_expr_mbt([Nop], I32), "0")
  assert_eq(eval_const_expr_mbt([Nop], I64), "0L")
}

///|
/// Phase 7-global: `eval_const_expr_mbt` の `V128Const` は 16 バイトを LE 4 lane
/// の `@simd.i32x4_const`（8 桁 hex）へビット保持で展開する。
test "emitter: eval_const_expr_mbt V128Const preserves all 16 bytes" {
  assert_eq(
    eval_const_expr_mbt([V128Const(0x0123456789ABCDEFL, -1L)], V128),
    "@simd.i32x4_const(0x89abcdef, 0x01234567, 0xffffffff, 0xffffffff)",
  )
  assert_eq(
    eval_const_expr_mbt([V128Const(-1L, 0x1122334455667788L)], V128),
    "@simd.i32x4_const(0xffffffff, 0xffffffff, 0x55667788, 0x11223344)",
  )
  assert_eq(
    eval_const_expr_mbt([V128Const(0L, 0L)], V128),
    "@simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)",
  )
  assert_eq(
    eval_const_expr_mbt([V128Const(-9223372036854775808L, 1L)], V128),
    "@simd.i32x4_const(0x00000000, 0x80000000, 0x00000001, 0x00000000)",
  )
}

///|
/// Phase 7-global: v128 global が無いときの rt/boot パッケージ設定は従来と
/// バイト単位で同一（`rt/moon.pkg` は空行 1 つ、`boot/moon.pkg` は import
/// ブロックのみ、`@simd` 依存なし）。scalar global の初期化は register_all に
/// そのまま載る。
test "emitter: scalar globals keep rt/boot packages and runtime unchanged" {
  let wm : WasmModule = {
    types: [],
    imports: [],
    func_type_indices: [],
    tables: [],
    memories: [],
    globals: [
      { val_type: I32, is_mut: true, init: [I32Const(7)], },
      { val_type: I64, is_mut: false, init: [I64Const(-2L)], },
      { val_type: F32, is_mut: true, init: [F32Const(1.5)], },
      { val_type: F64, is_mut: false, init: [F64Const(-2.25)], },
    ],
    tags: [],
    exports: [],
    start: None,
    elems: [],
    codes: [],
    datas: [],
    customs: [],
    func_names: {},
  }
  let out = transpile_with_ssa(wm, TranspileConfig::default("emitter/scalar"), {
    simplify: [],
    verify_each_pass: false,
  })
  let get = fn(suffix : String) -> String {
    match emitter_wb_file(out.files, suffix) {
      Some(c) => c
      None => abort("missing generated file: " + suffix)
    }
  }
  assert_eq(
    get("rt/moon.pkg"),
    "options(\n  targets: {\n    \"memory_js.mbt\": [\"js\"],\n    \"memory_native.mbt\": [\"not\", \"js\"],\n  },\n)\n",
  )
  let boot_pkg = get("boot/moon.pkg")
  assert_eq(boot_pkg, "import {\n  \"emitter/scalar/rt\" @rt,\n}\n")
  assert_true(!boot_pkg.contains("@simd"))
  let runtime = get("rt/runtime.mbt")
  assert_true(!runtime.contains("@simd."))
  assert_true(!runtime.contains("snap_push_v128"))
  assert_true(runtime.contains("  mut g_0 : Int\n"))
  assert_true(runtime.contains("  mut g_1 : Int64\n"))
  assert_true(runtime.contains("  mut g_2 : Float\n"))
  assert_true(runtime.contains("  mut g_3 : Double\n"))
  let reg = get("boot/register.mbt")
  assert_true(reg.contains("  rt.g_0 = 7\n"))
  assert_true(reg.contains("  rt.g_1 = -2L\n"))
  assert_true(
    reg.contains("  rt.g_2 = Float::reinterpret_from_int(1069547520)\n"),
  )
  assert_true(
    reg.contains("  rt.g_3 = (-4611123068473966592L).reinterpret_as_double()\n"),
  )
  assert_true(!reg.contains("@simd"))
}

///|
/// Phase 7-global: v128 global があるとき、`Runtime` の V128 フィールド・
/// `Runtime::new` のゼロ値・Snapshot の V128 直列化・`register_all` の
/// `@simd.i32x4_const` 初期化が生成され、rt/boot の `moon.pkg` に `@simd`
/// import と experimental 許可・警告抑制が付く。
test "emitter: v128 globals emit @simd runtime and bin pkg settings" {
  let wm : WasmModule = {
    types: [],
    imports: [],
    func_type_indices: [],
    tables: [],
    memories: [],
    globals: [
      {
        val_type: V128,
        is_mut: true,
        init: [V128Const(0x0123456789ABCDEFL, -1L)],
      },
    ],
    tags: [],
    exports: [],
    start: None,
    elems: [],
    codes: [],
    datas: [],
    customs: [],
    func_names: {},
  }
  let out = transpile_with_ssa(wm, TranspileConfig::default("emitter/v128"), {
    simplify: [],
    verify_each_pass: false,
  })
  let get = fn(suffix : String) -> String {
    match emitter_wb_file(out.files, suffix) {
      Some(c) => c
      None => abort("missing generated file: " + suffix)
    }
  }
  let rt_pkg = get("rt/moon.pkg")
  assert_true(rt_pkg.contains("\"moonbitlang/core/simd\" @simd,"))
  assert_true(
    rt_pkg.contains(
      "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n  targets: {\n    \"memory_js.mbt\": [\"js\"],\n    \"memory_native.mbt\": [\"not\", \"js\"],\n  },\n)",
    ),
  )
  assert_true(rt_pkg.contains("warnings = \"-alert_experimental\""))
  let boot_pkg = get("boot/moon.pkg")
  assert_true(boot_pkg.contains("\"moonbitlang/core/simd\" @simd,"))
  assert_true(boot_pkg.contains("allow-experimental-packages"))
  assert_true(boot_pkg.contains("warnings = \"-alert_experimental\""))
  let runtime = get("rt/runtime.mbt")
  assert_true(runtime.contains("  mut g_0 : V128\n"))
  assert_true(runtime.contains("    g_0: @simd.i32x4_const(0, 0, 0, 0),\n"))
  assert_true(
    runtime.contains("fn snap_push_v128(out : Array[Byte], v : V128)"),
  )
  assert_true(
    runtime.contains("fn snap_read_v128(raw : Bytes, pos : Ref[Int]) -> V128?"),
  )
  assert_true(runtime.contains("  snap_push_v128(out, self.g_0)\n"))
  assert_true(runtime.contains("snap_read_v128(raw, pos)"))
  assert_true(!runtime.contains("snap_push_i32(out, self.g_0)"))
  let reg = get("boot/register.mbt")
  assert_true(
    reg.contains(
      "  rt.g_0 = @simd.i32x4_const(0x89abcdef, 0x01234567, 0xffffffff, 0xffffffff)\n",
    ),
  )
  let meta = get("w2m_meta.json")
  assert_true(meta.contains("\"g_0\": \"V128\""))
}

///|
/// Phase 7-global: rt/boot の `moon.pkg` テンプレートの単体 golden。
test "emitter: rt_pkg_template toggles @simd settings" {
  assert_eq(
    rt_pkg_template(false),
    "options(\n  targets: {\n    \"memory_js.mbt\": [\"js\"],\n    \"memory_native.mbt\": [\"not\", \"js\"],\n  },\n)\n",
  )
  let with_simd = rt_pkg_template(true)
  assert_eq(
    with_simd,
    "import {\n  \"moonbitlang/core/simd\" @simd,\n}\n\n" +
    "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n  targets: {\n    \"memory_js.mbt\": [\"js\"],\n    \"memory_native.mbt\": [\"not\", \"js\"],\n  },\n)\n\n" +
    "warnings = \"-alert_experimental\"\n",
  )
}

///|
/// テスト補助: V128 引数 2 → V128 戻り値 1 の関数を複数持つモジュール。
/// 全関数を export して reachable にする（DCE で落ちないように）。
fn emitter_wb_simd_module(
  bodies : Array[Array[Instr]],
  func_names : Map[Int32, String],
) -> WasmModule {
  let types : Array[FuncType] = [{ params: [V128, V128], results: [V128], }]
  let func_type_indices : Array[Int32] = []
  let codes : Array[FuncBody] = []
  let exports : Array[Export] = []
  for i, body in bodies {
    func_type_indices.push(0)
    codes.push({ locals: [], body, })
    exports.push({ name: "f_\{i}", kind: Func, index: i, })
  }
  {
    types,
    imports: [],
    func_type_indices,
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports,
    start: None,
    elems: [],
    codes,
    datas: [],
    customs: [],
    func_names,
  }
}

///|
/// テスト補助: 生成ファイル一覧からパス末尾で内容を引く（欠落は abort）。
fn emitter_wb_get(files : Array[GeneratedFile], suffix : String) -> String {
  match emitter_wb_file(files, suffix) {
    Some(c) => c
    None => abort("missing generated file: " + suffix)
  }
}

///|
/// SIMD S6b: ヘルパ（quieting と pmin/pmax）の生成テキストと選択順を固定する。
/// 固定順は shape ごとに quiet → pmin → pmax（f32x4 3 個 → f64x2 3 個）。
/// 実 API 名は `@simd.v128_and_` / `@simd.v128_or_`（末尾アンダースコア）、
/// pmin/pmax は `f32x4_lt` / `f32x4_gt`（f64x2 は `f64x2_lt` / `f64x2_gt`）と
/// `v128_bitselect(b, a, m)`。
test "emitter: S6b helper templates and ordering" {
  let h32 = simd_quiet_f32x4_helper()
  assert_eq(
    h32,
    "///|\n" +
    "fn _w2m_quiet_f32x4(v : V128) -> V128 {\n" +
    "  let abs = @simd.v128_and_(v, @simd.i32x4_const(0x7fffffff, 0x7fffffff, 0x7fffffff, 0x7fffffff))\n" +
    "  let nan = @simd.i32x4_gt_u(abs, @simd.i32x4_const(0x7f800000, 0x7f800000, 0x7f800000, 0x7f800000))\n" +
    "  let q = @simd.v128_and_(nan, @simd.i32x4_const(0x00400000, 0x00400000, 0x00400000, 0x00400000))\n" +
    "  @simd.v128_or_(v, q)\n" +
    "}\n",
  )
  let h64 = simd_quiet_f64x2_helper()
  assert_eq(
    h64,
    "///|\n" +
    "fn _w2m_quiet_f64x2(v : V128) -> V128 {\n" +
    "  let abs = @simd.v128_and_(v, @simd.i64x2_const(0x7fffffffffffffff, 0x7fffffffffffffff))\n" +
    "  let nan = @simd.i64x2_gt_s(abs, @simd.i64x2_const(0x7ff0000000000000, 0x7ff0000000000000))\n" +
    "  let q = @simd.v128_and_(nan, @simd.i64x2_const(0x0008000000000000, 0x0008000000000000))\n" +
    "  @simd.v128_or_(v, q)\n" +
    "}\n",
  )
  let pmin32 = simd_pmin_f32x4_helper()
  assert_eq(
    pmin32,
    "///|\n" +
    "fn _w2m_pmin_f32x4(a : V128, b : V128) -> V128 {\n" +
    "  let m = @simd.f32x4_lt(b, a)\n" +
    "  @simd.v128_bitselect(b, a, m)\n" +
    "}\n",
  )
  let pmax32 = simd_pmax_f32x4_helper()
  assert_eq(
    pmax32,
    "///|\n" +
    "fn _w2m_pmax_f32x4(a : V128, b : V128) -> V128 {\n" +
    "  let m = @simd.f32x4_gt(b, a)\n" +
    "  @simd.v128_bitselect(b, a, m)\n" +
    "}\n",
  )
  let pmin64 = simd_pmin_f64x2_helper()
  assert_eq(
    pmin64,
    "///|\n" +
    "fn _w2m_pmin_f64x2(a : V128, b : V128) -> V128 {\n" +
    "  let m = @simd.f64x2_lt(b, a)\n" +
    "  @simd.v128_bitselect(b, a, m)\n" +
    "}\n",
  )
  let pmax64 = simd_pmax_f64x2_helper()
  assert_eq(
    pmax64,
    "///|\n" +
    "fn _w2m_pmax_f64x2(a : V128, b : V128) -> V128 {\n" +
    "  let m = @simd.f64x2_gt(b, a)\n" +
    "  @simd.v128_bitselect(b, a, m)\n" +
    "}\n",
  )
  assert_eq(
    simd_helpers_source(false, false, false, false, false, false, false, false),
    "",
  )
  assert_eq(
    simd_helpers_source(true, false, false, false, false, false, false, false),
    h32,
  )
  assert_eq(
    simd_helpers_source(false, false, true, false, false, false, false, false),
    pmin32,
  )
  assert_eq(
    simd_helpers_source(false, false, false, true, false, false, false, false),
    pmax32,
  )
  assert_eq(
    simd_helpers_source(false, false, false, false, true, false, false, false),
    h64,
  )
  assert_eq(
    simd_helpers_source(false, false, false, false, false, false, true, false),
    pmin64,
  )
  assert_eq(
    simd_helpers_source(false, false, false, false, false, false, false, true),
    pmax64,
  )
  // 全 8 種（neg は false）の固定順: f32 quiet → pmin → pmax、f64 quiet → pmin → pmax。
  assert_eq(
    simd_helpers_source(true, false, true, true, true, false, true, true),
    h32 + pmin32 + pmax32 + h64 + pmin64 + pmax64,
  )
  // neg ヘルパは単独でも生成でき、固定順では quiet の直後に置かれる。
  let n32 = simd_neg_f32x4_helper()
  let n64 = simd_neg_f64x2_helper()
  assert_eq(
    simd_helpers_source(false, true, false, false, false, false, false, false),
    n32,
  )
  assert_eq(
    simd_helpers_source(false, false, false, false, false, true, false, false),
    n64,
  )
  assert_eq(
    simd_helpers_source(true, true, false, false, true, true, false, false),
    h32 + n32 + h64 + n64,
  )
  // 混在時も shape ごとの順（quiet が pmin より前）を維持する。
  assert_eq(
    simd_helpers_source(true, false, true, false, true, false, false, true),
    h32 + pmin32 + h64 + pmax64,
  )
}

///|
/// SIMD S6b: f32x4.min を含む chunk は先頭に f32 ヘルパだけを 1 個追加し、
/// 関数本体は `_w2m_quiet_f32x4(@simd.f32x4_min(...))` の包み形になる。
/// ヘルパ追加後の chunk に `@simd.` があるため `@simd` import が付く。
test "emitter: f32x4.min chunk gets f32 quiet helper and @simd import" {
  let wm = emitter_wb_simd_module(
    [[LocalGet(0), LocalGet(1), V128FloatBin(F32x4, Min)]],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/quiet_f32"),
    { simplify: [], verify_each_pass: false, },
  )
  let funcs = emitter_wb_get(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    simd_quiet_f32x4_helper() +
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = _w2m_quiet_f32x4(@simd.f32x4_min(p_0, p_1))\n" +
    "  return v_2\n" +
    "}\n",
  )
  assert_true(!funcs.contains("_w2m_quiet_f64x2"))
  let pkg = emitter_wb_get(out.files, "chunk_000/moon.pkg")
  assert_eq(pkg, chunk_pkg_template("emitter/quiet_f32", true))
  assert_true(pkg.contains("\"moonbitlang/core/simd\" @simd,"))
}

///|
/// SIMD S6b: 両 shape の対象演算を含む chunk は f32 ヘルパ → f64 ヘルパの順で
/// 各 1 個だけ先頭に置く。chunk が片方しか使わなくても、実際に呼ばれた
/// shape のヘルパだけが付く。
test "emitter: both shapes add f32 then f64 helpers only once" {
  let wm = emitter_wb_simd_module(
    [
      [LocalGet(0), LocalGet(1), V128FloatBin(F32x4, Min)],
      [LocalGet(0), V128FloatUn(F64x2, Nearest)],
    ],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/quiet_both"),
    { simplify: [], verify_each_pass: false, },
  )
  let funcs = emitter_wb_get(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    simd_helpers_source(true, false, false, false, true, false, false, false) +
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = _w2m_quiet_f32x4(@simd.f32x4_min(p_0, p_1))\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = _w2m_quiet_f64x2(@simd.f64x2_nearest(p_0))\n" +
    "  return v_2\n" +
    "}\n",
  )
  let pkg = emitter_wb_get(out.files, "chunk_000/moon.pkg")
  assert_eq(pkg, chunk_pkg_template("emitter/quiet_both", true))
}

///|
/// SIMD S6b: pmin/pmax だけの chunk は比較 + bitselect のヘルパを追加し、本体は
/// `_w2m_pmin_f32x4(a, b)` の直接呼び出しになる。`@simd.f32x4_pmin` は生成
/// されない。本体に `@simd.` は無いが、追加後のヘルパに `@simd.` があるため
/// `@simd` import が付く。
test "emitter: pmin chunk gets compare+bitselect helper and @simd import" {
  let wm = emitter_wb_simd_module(
    [[LocalGet(0), LocalGet(1), V128FloatBin(F32x4, Pmin)]],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/pmin_f32"),
    { simplify: [], verify_each_pass: false, },
  )
  let funcs = emitter_wb_get(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    simd_pmin_f32x4_helper() +
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = _w2m_pmin_f32x4(p_0, p_1)\n" +
    "  return v_2\n" +
    "}\n",
  )
  assert_true(!funcs.contains("@simd.f32x4_pmin"))
  assert_true(!funcs.contains("_w2m_quiet_"))
  let pkg = emitter_wb_get(out.files, "chunk_000/moon.pkg")
  assert_eq(pkg, chunk_pkg_template("emitter/pmin_f32", true))
  assert_true(pkg.contains("\"moonbitlang/core/simd\" @simd,"))
}

///|
/// SIMD S6b: pmin/pmax 4 種をすべて使う chunk は f32 pmin → f32 pmax →
/// f64 pmin → f64 pmax の順で各 1 個のヘルパを先頭に置き、呼び出しは a → b の
/// 順の直接呼び出しになる。
test "emitter: all four pmin/pmax helpers are emitted once in fixed order" {
  let wm = emitter_wb_simd_module(
    [
      [LocalGet(0), LocalGet(1), V128FloatBin(F32x4, Pmin)],
      [LocalGet(0), LocalGet(1), V128FloatBin(F32x4, Pmax)],
      [LocalGet(0), LocalGet(1), V128FloatBin(F64x2, Pmin)],
      [LocalGet(0), LocalGet(1), V128FloatBin(F64x2, Pmax)],
    ],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/pmax_all"),
    { simplify: [], verify_each_pass: false, },
  )
  let funcs = emitter_wb_get(out.files, "chunk_000/funcs.mbt")
  let body = "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = _w2m_pmin_f32x4(p_0, p_1)\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = _w2m_pmax_f32x4(p_0, p_1)\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_2(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = _w2m_pmin_f64x2(p_0, p_1)\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_3(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = _w2m_pmax_f64x2(p_0, p_1)\n" +
    "  return v_2\n" +
    "}\n"
  assert_eq(
    funcs,
    simd_helpers_source(false, false, true, true, false, false, true, true) +
    body,
  )
  assert_true(!funcs.contains("@simd.f32x4_pmin"))
  assert_true(!funcs.contains("@simd.f32x4_pmax"))
  assert_true(!funcs.contains("@simd.f64x2_pmin"))
  assert_true(!funcs.contains("@simd.f64x2_pmax"))
  assert_eq(
    emitter_wb_get(out.files, "chunk_000/moon.pkg"),
    chunk_pkg_template("emitter/pmax_all", true),
  )
}

///|
/// SIMD S6b: ヘルパの並びは本体の出現順ではなく固定順（shape ごとに
/// quiet → pmin → pmax）。pmin が先に現れても quiet ヘルパが前に置かれる。
test "emitter: helper order is fixed independent of body order" {
  let wm = emitter_wb_simd_module(
    [
      [LocalGet(0), LocalGet(1), V128FloatBin(F32x4, Pmin)],
      [LocalGet(0), LocalGet(1), V128FloatBin(F32x4, Min)],
      [LocalGet(0), LocalGet(1), V128FloatBin(F64x2, Pmax)],
      [LocalGet(0), V128FloatUn(F64x2, Nearest)],
    ],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/helper_order"),
    { simplify: [], verify_each_pass: false, },
  )
  let funcs = emitter_wb_get(out.files, "chunk_000/funcs.mbt")
  let expected_prefix = simd_helpers_source(
    true, false, true, false, true, false, false, true,
  )
  assert_true(funcs.has_prefix(expected_prefix))
  assert_true(funcs.contains("  let v_2 = _w2m_pmin_f32x4(p_0, p_1)\n"))
  assert_true(
    funcs.contains("  let v_2 = _w2m_quiet_f32x4(@simd.f32x4_min(p_0, p_1))\n"),
  )
  assert_true(funcs.contains("  let v_2 = _w2m_pmax_f64x2(p_0, p_1)\n"))
  assert_true(
    funcs.contains("  let v_2 = _w2m_quiet_f64x2(@simd.f64x2_nearest(p_0))\n"),
  )
}

///|
/// SIMD S6b: 対象外（add/sqrt）だけの chunk はヘルパを追加せず、funcs.mbt は
/// 従来とバイト単位で同一。本体に `@simd.` があるので import は従来どおり付く。
test "emitter: non-target SIMD chunk gets no helper and is byte-identical" {
  let wm = emitter_wb_simd_module(
    [
      [
        LocalGet(0),
        LocalGet(1),
        V128FloatBin(F32x4, Add),
        LocalGet(0),
        V128FloatUn(F64x2, Sqrt),
        V128Xor,
      ],
    ],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/quiet_none"),
    { simplify: [], verify_each_pass: false, },
  )
  let funcs = emitter_wb_get(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = @simd.f32x4_add(p_0, p_1)\n" +
    "  let v_3 = @simd.f64x2_sqrt(p_0)\n" +
    "  let v_4 = @simd.v128_xor(v_2, v_3)\n" +
    "  return v_4\n" +
    "}\n",
  )
  assert_true(!funcs.contains("_w2m_"))
  assert_eq(
    emitter_wb_get(out.files, "chunk_000/moon.pkg"),
    chunk_pkg_template("emitter/quiet_none", true),
  )
}

///|
/// SIMD S6b: 対象演算の結果が未使用なら lower の DCE で消え、ヘルパ呼び出しも
/// 残らない。chunk は `@simd` を一切使わないので import も付かず、funcs.mbt は
/// ヘルパ無しの従来形とバイト同一。
test "emitter: dropped target op leaves chunk without helper or @simd import" {
  let wm = emitter_wb_simd_module(
    [
      [
        LocalGet(0),
        LocalGet(1),
        V128FloatBin(F32x4, Min),
        Drop,
        LocalGet(0),
        LocalGet(1),
        V128FloatBin(F32x4, Pmin),
        Drop,
        LocalGet(0),
      ],
    ],
    {},
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/quiet_dce"),
    { simplify: [], verify_each_pass: false, },
  )
  let funcs = emitter_wb_get(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n  return p_0\n}\n",
  )
  assert_true(!funcs.contains("_w2m_"))
  let pkg = emitter_wb_get(out.files, "chunk_000/moon.pkg")
  assert_eq(pkg, chunk_pkg_template("emitter/quiet_dce", false))
  assert_true(!pkg.contains("@simd"))
}

///|
/// SIMD S6b: custom name section 由来の関数名コメントに `_w2m_quiet_f32x4(`、
/// `_w2m_pmin_f32x4(` や `@simd.` が含まれても、ヘルパ追加・`@simd` import
/// 判定の対象にしない（コメント行を除いた本文で判定する）。
test "emitter: helper detection ignores custom function name comments" {
  let wm = emitter_wb_simd_module(
    [[LocalGet(0)]],
    Map([(0, "x _w2m_quiet_f32x4(@simd.f32x4_min(y) _w2m_pmin_f32x4(")]),
  )
  let out = transpile_with_ssa(
    wm,
    TranspileConfig::default("emitter/quiet_comment"),
    { simplify: [], verify_each_pass: false, },
  )
  let funcs = emitter_wb_get(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "// wasm func #0: x _w2m_quiet_f32x4(@simd.f32x4_min(y) _w2m_pmin_f32x4(\n" +
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  return p_0\n" +
    "}\n",
  )
  assert_true(!funcs.contains("fn _w2m_quiet_f32x4"))
  assert_true(!funcs.contains("fn _w2m_pmin_f32x4"))
  let pkg = emitter_wb_get(out.files, "chunk_000/moon.pkg")
  assert_eq(pkg, chunk_pkg_template("emitter/quiet_comment", false))
  assert_true(!pkg.contains("@simd"))
}

///|
test "ssa dump: emit_dump=false skips writes and overflow guard raises TranspileError" {
  let off = SsaBuildStats::new(emit_dump=false)
  off.write_dump_str("// ignored dump payload\n")
  assert_eq(off.dump_len, 0L)
  assert_eq(off.dump.to_string(), "")

  let guarded = SsaBuildStats::new(emit_dump=true, dump_limit=16L)
  guarded.write_dump_str("0123456789")
  assert_eq(guarded.dump_len, 10L)
  let mut overflowed = false
  guarded.write_dump_str("abcdefg") catch {
    TranspileError(msg) =>
      overflowed = msg.contains("safe in-memory StringBuilder limit")
  }
  assert_true(overflowed)
  assert_eq(guarded.dump_len, 10L)
}

///|
test "inline_pass: inlines small leaf callee and skips overridden/recursive callees" {
  // f0(x) = x + 1 (small leaf); f1(x) = f0(x) * 2
  let m : WasmModule = {
    types: [{ params: [I32], results: [I32], }],
    imports: [],
    func_type_indices: [0, 0],
    tables: [],
    memories: [],
    globals: [],
    tags: [],
    exports: [
      { name: "inc", kind: Func, index: 0, },
      { name: "caller", kind: Func, index: 1, },
    ],
    start: None,
    elems: [],
    codes: [
      { locals: [], body: [LocalGet(0), I32Const(1), I32Add], },
      { locals: [], body: [LocalGet(0), Call(0), I32Const(2), I32Mul], },
    ],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
  let out_on = transpile(m, TranspileConfig::default("emitter/inline_on"))
  let funcs_on = emitter_wb_get(out_on.files, "chunk_000/funcs.mbt")
  assert_false(funcs_on.contains("f_0(rt, "))
  assert_eq(out_on.stats.direct_intra_chunk_calls, 0)

  let out_off = transpile(m, {
    ..TranspileConfig::default("emitter/inline_off"),
    enable_inline: false,
  })
  let funcs_off = emitter_wb_get(out_off.files, "chunk_000/funcs.mbt")
  assert_true(funcs_off.contains("f_0(rt, "))
  assert_eq(out_off.stats.direct_intra_chunk_calls, 1)
}

///|
test "simd_scalar: Auto emits target-branched funcs_scalar.mbt, Scalar emits single scalar funcs.mbt, Native keeps @simd" {
  let m : WasmModule = {
    types: [{ params: [I32, I32], results: [I32], }],
    imports: [],
    func_type_indices: [0],
    tables: [],
    memories: [{ min: 1, max: None, is_memory64: false, shared: false, }],
    globals: [],
    tags: [],
    exports: [{ name: "vadd", kind: Func, index: 0, }],
    start: None,
    elems: [],
    codes: [
      {
        locals: [],
        body: [
          LocalGet(0),
          V128Load({ align: 4, offset: 0, }),
          LocalGet(1),
          V128Load({ align: 4, offset: 0, }),
          I32x4Bin(Add),
          V128ExtractLane(I32x4, 0),
        ],
      },
    ],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
  let out_auto = transpile(m, TranspileConfig::default("emitter/simd_auto"))
  let auto_pkg = emitter_wb_get(out_auto.files, "chunk_000/moon.pkg")
  let auto_scalar = emitter_wb_get(out_auto.files, "chunk_000/funcs_scalar.mbt")
  let auto_native = emitter_wb_get(out_auto.files, "chunk_000/funcs.mbt")
  assert_true(
    auto_pkg.contains("\"funcs_scalar.mbt\": [ \"js\", \"wasm-gc\" ]"),
  )
  assert_true(auto_scalar.contains("load_i32_unchecked"))
  assert_false(auto_scalar.contains("@simd."))
  assert_true(auto_native.contains("@simd.i32x4_add"))

  let out_scalar = transpile(m, {
    ..TranspileConfig::default("emitter/simd_scalar"),
    simd_mode: Scalar,
  })
  let scalar_pkg = emitter_wb_get(out_scalar.files, "chunk_000/moon.pkg")
  let scalar_funcs = emitter_wb_get(out_scalar.files, "chunk_000/funcs.mbt")
  assert_true(
    emitter_wb_file(out_scalar.files, "chunk_000/funcs_scalar.mbt") is None,
  )
  assert_false(scalar_pkg.contains("@simd"))
  assert_true(scalar_funcs.contains("load_i32_unchecked"))

  let out_native = transpile(m, {
    ..TranspileConfig::default("emitter/simd_native"),
    simd_mode: Native,
  })
  assert_true(
    emitter_wb_file(out_native.files, "chunk_000/funcs_scalar.mbt") is None,
  )
  assert_true(
    emitter_wb_get(out_native.files, "chunk_000/funcs.mbt").contains(
      "@simd.i32x4_add",
    ),
  )
}

///|
test "phase29-c: non-throwing functions omit raise and get boundary _eh wrappers" {
  let m : WasmModule = {
    types: [{ params: [I32], results: [I32], }, { params: [], results: [], }],
    imports: [],
    func_type_indices: [0, 0, 0],
    tables: [],
    memories: [],
    globals: [],
    tags: [1],
    exports: [
      { name: "leaf", kind: Func, index: 0, },
      { name: "caller_pure", kind: Func, index: 1, },
      { name: "thrower", kind: Func, index: 2, },
    ],
    start: None,
    elems: [],
    codes: [
      // f_0: pure leaf (does not throw)
      { locals: [], body: [LocalGet(0), I32Const(1), I32Add], },
      // f_1: calls pure leaf f_0 in same chunk (does not throw)
      { locals: [], body: [LocalGet(0), Call(0)], },
      // f_2: throws tag 0 (may throw)
      { locals: [], body: [Throw(0), LocalGet(0)], },
    ],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
  let plan = build_module_plan(m, TranspileConfig::default("emitter/eh_opt"))
  assert_true(plan.eh)
  assert_false(plan.func_may_throw[0])
  assert_false(plan.func_may_throw[1])
  assert_true(plan.func_may_throw[2])

  let out = transpile(m, TranspileConfig::default("emitter/eh_opt"))
  let chunk0 = emitter_wb_get(out.files, "chunk_000/funcs.mbt")
  let reg = emitter_wb_get(out.files, "boot/register.mbt")
  // Pure functions omit `raise @rt.WasmException`
  assert_true(
    chunk0.contains("pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {"),
  )
  assert_true(
    chunk0.contains("pub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int {"),
  )
  // Throwing function keeps `raise @rt.WasmException`
  assert_true(
    chunk0.contains(
      "pub fn f_2(rt : @rt.Runtime, p_0 : Int) -> Int raise @rt.WasmException {",
    ),
  )
  // Boundary _eh wrappers emitted for pure functions only
  assert_true(
    chunk0.contains(
      "pub fn f_0_eh(rt : @rt.Runtime, p_0 : Int) -> Int raise @rt.WasmException {",
    ),
  )
  assert_true(
    chunk0.contains(
      "pub fn f_1_eh(rt : @rt.Runtime, p_0 : Int) -> Int raise @rt.WasmException {",
    ),
  )
  assert_false(chunk0.contains("pub fn f_2_eh("))
  // Table registration uses _eh wrappers for pure funcs and direct name for throwing func
  assert_true(reg.contains("rt.fn_sig_0[0] = @chunk_000.f_0_eh"))
  assert_true(reg.contains("rt.fn_sig_0[1] = @chunk_000.f_1_eh"))
  assert_true(reg.contains("rt.fn_sig_0[2] = @chunk_000.f_2"))
}

///|
test "phase29-c: cross-chunk and transitive throwing calls stay raising" {
  let m : WasmModule = {
    types: [{ params: [I32], results: [I32], }, { params: [], results: [], }],
    imports: [],
    func_type_indices: [0, 0, 0],
    tables: [],
    memories: [],
    globals: [],
    tags: [1],
    exports: [
      { name: "leaf", kind: Func, index: 0, },
      { name: "cross_caller", kind: Func, index: 1, },
      { name: "thrower", kind: Func, index: 2, },
    ],
    start: None,
    elems: [],
    codes: [
      // f_0 in chunk_000: pure
      { locals: [], body: [LocalGet(0), I32Const(2), I32Add], },
      // f_1 in chunk_001: calls f_0 across chunk boundary -> must stay raising
      { locals: [], body: [LocalGet(0), Call(0)], },
      // f_2 in chunk_002: throws
      { locals: [], body: [Throw(0), LocalGet(0)], },
    ],
    datas: [],
    customs: [],
    func_names: Map([]),
  }
  let cfg = { ..TranspileConfig::default("emitter/eh_cross"), chunk_size: 1, }
  let plan = build_module_plan(m, cfg)
  assert_true(plan.eh)
  assert_false(plan.func_may_throw[0])
  assert_true(plan.func_may_throw[1])
  assert_true(plan.func_may_throw[2])
}
