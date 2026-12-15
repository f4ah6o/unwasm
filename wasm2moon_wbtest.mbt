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
    exports: [],
    start: None,
    elems: [],
    codes: [],
    datas: [],
    customs: [],
    func_names: {},
  }
  let out = transpile_with_ssa(wm, TranspileConfig::default("emitter/scalar"), {
    mode: SsaOn,
    strict: true,
    simplify: [],
  })
  let get = fn(suffix : String) -> String {
    match emitter_wb_file(out.files, suffix) {
      Some(c) => c
      None => abort("missing generated file: " + suffix)
    }
  }
  assert_eq(get("rt/moon.pkg"), "\n")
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
    exports: [],
    start: None,
    elems: [],
    codes: [],
    datas: [],
    customs: [],
    func_names: {},
  }
  let out = transpile_with_ssa(wm, TranspileConfig::default("emitter/v128"), {
    mode: SsaOn,
    strict: true,
    simplify: [],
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
      "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)",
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
  assert_eq(rt_pkg_template(false), "\n")
  let with_simd = rt_pkg_template(true)
  assert_eq(
    with_simd,
    "import {\n  \"moonbitlang/core/simd\" @simd,\n}\n\n" +
    "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\n" +
    "warnings = \"-alert_experimental\"\n",
  )
}
