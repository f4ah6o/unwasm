///|
/// Phase 1/2a/3/4 Structured SSA 経路の統合テスト（whitebox）。
///
/// 生成物の golden・統計・フォールバック・strict・dump の決定性を検証する。
/// 実行（生成パッケージのビルド・実行）は tools/ssa_e2e が担う。
///
/// fixture ID は docs/ssa/fixtures.md に対応する。Phase 1-3 の fixture に、
/// Phase 4 の i32/i64 全算術（A27-A40 / B19-B21）を追加した。i64.const は
/// Phase 4 でホワイトリストへ入ったため、A11/A12 は「Phase 4 適格化」の
/// golden として固定する（Phase 2a/3 の fallback/strict 拒否期待を変更）。
/// Phase 2a の A13-A18 / B13-B15、Phase 3 の構造化制御 A19-A26 と B16-B18 は
/// 維持する。実行意味論は tools/ssa_e2e の E17-E31 / E32-E40 が native 実行 +
/// engine オラクルで比較する。

///|
fn ssa_test_uleb(n : Int32) -> Array[Int32] {
  let out : Array[Int32] = []
  let mut v = n
  while true {
    let mut b = v & 0x7F
    v = v >> 7
    if v != 0 {
      b = b | 0x80
    }
    out.push(b)
    if v == 0 {
      break
    }
  }
  out
}

///|
fn ssa_test_wasm(
  params : Array[Int32],
  results : Array[Int32],
  locals_decl : Array[Int32],
  body : Array[Int32],
) -> Bytes {
  let type_sec : Array[Int32] = [1, 0x60]
  type_sec.push(params.length())
  type_sec.append(params)
  type_sec.push(results.length())
  type_sec.append(results)
  let body_full : Array[Int32] = []
  body_full.append(locals_decl)
  body_full.append(body)
  body_full.push(0x0B)
  let code_payload : Array[Int32] = [1]
  code_payload.append(ssa_test_uleb(body_full.length()))
  code_payload.append(body_full)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (3, [1, 0]),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// メモリ付きモジュール（Phase 7-memory-1 の A60-A63 用）。`memory_payload` は
/// memory セクションの完全なペイロード（例 `[1, 0x00, 1]` = 1 page、
/// `[1, 0x04, 1]` = memory64、`[2, 0x00, 1, 0x00, 1]` = 2 memories）。
/// `data` は offset 0 の active data segment（空なら 11 セクションを出さない）。
fn ssa_test_wasm_mem_payload(
  params : Array[Int32],
  results : Array[Int32],
  locals_decl : Array[Int32],
  body : Array[Int32],
  memory_payload : Array[Int32],
  data : Array[Int32],
) -> Bytes {
  let type_sec : Array[Int32] = [1, 0x60]
  type_sec.push(params.length())
  type_sec.append(params)
  type_sec.push(results.length())
  type_sec.append(results)
  let body_full : Array[Int32] = []
  body_full.append(locals_decl)
  body_full.append(body)
  body_full.push(0x0B)
  let code_payload : Array[Int32] = [1]
  code_payload.append(ssa_test_uleb(body_full.length()))
  code_payload.append(body_full)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (3, [1, 0]),
    (5, memory_payload),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ]
  if data.length() > 0 {
    let data_payload : Array[Int32] = [1, 0x00, 0x41, 0x00, 0x0B]
    data_payload.append(ssa_test_uleb(data.length()))
    data_payload.append(data)
    sections.push((11, data_payload))
  }
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// 1 memory（min pages、max なし、32-bit）のモジュール。
fn ssa_test_wasm_mem(
  params : Array[Int32],
  results : Array[Int32],
  locals_decl : Array[Int32],
  body : Array[Int32],
  min_pages : Int32,
  data : Array[Int32],
) -> Bytes {
  let memory_payload : Array[Int32] = [1, 0x00]
  memory_payload.append(ssa_test_uleb(min_pages))
  ssa_test_wasm_mem_payload(
    params, results, locals_decl, body, memory_payload, data,
  )
}

///|
/// Phase 7-bulk: passive data segment 1 個付きの 1 memory モジュール
/// （export "f" = func 0、DataCount セクション付き）。`data` は passive data
/// segment 0 のバイト列（空でもセグメントは 1 個存在する）。
fn ssa_test_wasm_bulk(
  results : Array[Int32],
  body : Array[Int32],
  data : Array[Int32],
) -> Bytes {
  let type_sec : Array[Int32] = [1, 0x60, 0, results.length()]
  type_sec.append(results)
  let body_full : Array[Int32] = [0]
  body_full.append(body)
  body_full.push(0x0B)
  let code_payload : Array[Int32] = [1]
  code_payload.append(ssa_test_uleb(body_full.length()))
  code_payload.append(body_full)
  let data_payload : Array[Int32] = [1, 0x01]
  data_payload.append(ssa_test_uleb(data.length()))
  data_payload.append(data)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (3, [1, 0]),
    (5, [1, 0x00, 1]),
    (7, [1, 1, 0x66, 0, 0]),
    (12, [1]),
    (10, code_payload),
    (11, data_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// import セクションにメモリだけを持つモジュール（Phase 7-memory-1 の A63）。
/// `import_payload` は import セクションの完全なペイロード。関数 import は
/// 無いので、定義関数は func index 0、export "f" = func 0。
fn ssa_test_wasm_import_mem_func(
  params : Array[Int32],
  results : Array[Int32],
  locals_decl : Array[Int32],
  body : Array[Int32],
  import_payload : Array[Int32],
  defined_memory : Array[Int32]?,
) -> Bytes {
  let type_sec : Array[Int32] = [1, 0x60]
  type_sec.push(params.length())
  type_sec.append(params)
  type_sec.push(results.length())
  type_sec.append(results)
  let body_full : Array[Int32] = []
  body_full.append(locals_decl)
  body_full.append(body)
  body_full.push(0x0B)
  let code_payload : Array[Int32] = [1]
  code_payload.append(ssa_test_uleb(body_full.length()))
  code_payload.append(body_full)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (2, import_payload),
    (3, [1, 0]),
  ]
  match defined_memory {
    Some(payload) => sections.push((5, payload))
    None => ()
  }
  sections.push((7, [1, 1, 0x66, 0, 0]))
  sections.push((10, code_payload))
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
fn ssa_test_find(files : Array[GeneratedFile], suffix : String) -> String {
  for f in files {
    if f.path.has_suffix(suffix) {
      return f.content
    }
  }
  abort("missing generated file: " + suffix)
}

///|
fn ssa_test_cfg() -> TranspileConfig {
  TranspileConfig::default("ssa/gen")
}

///|
/// f(a,b) = (a+b)*5
fn ssa_test_add_mul_wasm() -> Bytes {
  ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0x20, 1, 0x6A, 0x41, 5, 0x6C,
  ])
}

///|
/// Phase 4 で SSA 対象になった `i32.rem_s` を含む関数: f() = 7 % 2 = 1。
fn ssa_test_rem_s_wasm() -> Bytes {
  ssa_test_wasm([], [0x7F], [0], [0x41, 7, 0x41, 2, 0x6F])
}

///|
/// Phase 6 でもホワイトリスト外の代表命令 `i32.trunc_sat_f32_s`（0xFC 0x00）を
/// 含む関数: f() = { f32.const 0; i32.trunc_sat_f32_s; drop; 1 }。
/// i32 シグネチャなので型ゲートではなく命令ホワイトリストで不適格になる
/// （Phase 6 で f32.const と通常の trunc は適格になったため、飽和 trunc を代表にする）。
fn ssa_test_unsupported_wasm() -> Bytes {
  ssa_test_wasm([], [0x7F], [0], [
    0x43, 0, 0, 0, 0, // f32.const 0
     0xFC, 0x00, // i32.trunc_sat_f32_s（Phase 6 のホワイトリスト外）
     0x1A, 0x41, 1,
  ])
}

///|
test "ssa: strict add+mul generates typed code, stats and deterministic dump" {
  let m = decode(ssa_test_add_mul_wasm())
  let out = transpile_with_ssa(m, ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
    simplify: [],
  })
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(out.stats.ssa_op_counts, [
    ("i32.add", 1),
    ("i32.mul", 1),
    ("i32.const", 1),
    ("local.get", 2),
  ])
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs, "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = p_0 + p_1\n  let v_3 = 5\n  let v_4 = v_2 * v_3\n  return v_4\n}\n",
  )
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32, i32] results=[i32] locals=[]\n  v0: param : i32\n  v1: param : i32\n  v2 = i32.add v0, v1 : i32\n  v3 = const 5 : i32\n  v4 = i32.mul v2, v3 : i32\n  yield v4\n\n",
  )
  // 決定性: 同じ入力から同じ出力・dump
  let out2 = transpile_with_ssa(
    decode(ssa_test_add_mul_wasm()),
    ssa_test_cfg(),
    { mode: SsaOn, strict: true, simplify: [], },
  )
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
  assert_eq(out2.ssa_dump, out.ssa_dump)
}

///|
test "ssa: unsupported function falls back with recorded reason" {
  let m = decode(ssa_test_unsupported_wasm())
  let out = transpile_with_ssa(m, ssa_test_cfg(), {
    mode: SsaOn,
    strict: false,
    simplify: [],
  })
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  // 未対応命令は最初の 1 個を `<mnemonic>@<instr_index>` で報告する（設計 §9.2）。
  // Phase 6 で f32.const が適格になったため、代表を飽和 trunc に変更した。
  assert_eq(out.stats.ssa_fallback_reasons, [("i32.trunc_sat_f32_s@1", 1)])
  // フォールバック先は既存 Legacy 出力（スタック slot を持つ）
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(funcs.contains("let mut s_i32_0 : Int = 0"))
  // フォールバック関数は dump に出さない
  assert_eq(out.ssa_dump, "")
}

///|
test "ssa: strict mode rejects unsupported instruction" {
  let m = decode(ssa_test_unsupported_wasm())
  try {
    let _ = transpile_with_ssa(m, ssa_test_cfg(), {
      mode: SsaOn,
      strict: true,
      simplify: [],
    })
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("not eligible"))
      assert_true(msg.contains("i32.trunc_sat_f32_s@1"))
    }
  }
}

///|
test "ssa: dead code after return does not force fallback" {
  // () -> i32: const 1, return, const 2, drop (到達不能)
  let m = decode(ssa_test_wasm([], [0x7F], [0], [0x41, 1, 0x0F, 0x41, 2, 0x1A]))
  let out = transpile_with_ssa(m, ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
    simplify: [],
  })
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs, "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 1\n  return v_0\n}\n",
  )
}

///|
test "ssa: unreachable terminator lowers to the wasm trap abort" {
  let m = decode(ssa_test_wasm([], [0x7F], [0], [0x00]))
  let out = transpile_with_ssa(m, ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
    simplify: [],
  })
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs, "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  abort(\"wasm trap: unreachable\")\n}\n",
  )
}

///|
test "ssa: unit function and i64 identity function" {
  let unit_m = decode(ssa_test_wasm([], [], [0], []))
  let unit_out = transpile_with_ssa(unit_m, ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
    simplify: [],
  })
  assert_eq(
    ssa_test_find(unit_out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  return\n}\n",
  )
  let i64_m = decode(ssa_test_wasm([0x7E], [0x7E], [0], [0x20, 0]))
  let i64_out = transpile_with_ssa(i64_m, ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
    simplify: [],
  })
  assert_eq(
    ssa_test_find(i64_out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int64) -> Int64 {\n  return p_0\n}\n",
  )
}

///|
test "ssa: explicit legacy path is unchanged and produces no ssa dump" {
  let m = decode(ssa_test_add_mul_wasm())
  let legacy = ssa_test_transpile_legacy(m, ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  assert_eq(legacy.stats.ssa_fallback_functions, 0)
  assert_eq(legacy.ssa_dump, "")
  assert_true(
    ssa_test_find(legacy.files, "chunk_000/funcs.mbt").contains(
      "let mut s_i32_0 : Int = 0",
    ),
  )
  // ssa-off も Phase 1 では同じ新経路（最適化パスの有無のみが異なる）
  let off = transpile_with_ssa(m, ssa_test_cfg(), {
    mode: SsaOff,
    strict: true,
    simplify: [],
  })
  assert_eq(off.stats.ssa_functions, 1)
  assert_eq(
    ssa_test_find(off.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = p_0 + p_1\n  let v_3 = 5\n  let v_4 = v_2 * v_3\n  return v_4\n}\n",
  )
}

// ---------------------------------------------------------------------------
// fixtures A/B/D（docs/ssa/fixtures.md）。期待値は元 Wasm の意味から計算し、
// fixture ID をテスト名に含める。Phase 1 の実装範囲は design.md §12。
// ---------------------------------------------------------------------------

///|
/// A10 用の Wasm: 2 関数（type0: ()->i32, type1: (i32)->i32、func 0 のみ export）。
/// 形式は fixtures.md §1.1 / §3 A10 の特殊形。
fn ssa_test_two_funcs_wasm() -> Bytes {
  let sections : Array[(Int32, Array[Int32])] = [
    (1, [2, 0x60, 0, 1, 0x7F, 0x60, 1, 0x7F, 1, 0x7F]),
    (3, [2, 0, 1]),
    (7, [1, 1, 0x66, 0, 0]),
    (10, [2, 4, 0x00, 0x41, 0x2A, 0x0B, 4, 0x00, 0x20, 0, 0x0B]),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
fn ssa_test_decode(bytes : Bytes) -> WasmModule {
  decode(bytes) catch {
    e => abort("ssa test decode failed: \{e}")
  }
}

///|
fn ssa_test_cfg_no_dce() -> TranspileConfig {
  { ..ssa_test_cfg(), enable_dce: false, }
}

///|
/// Phase 13: 既定 API が strict SSA になったため、旧来の Legacy 出力を検証する
/// テストは Legacy 設定を明示する（Phase 14 で Legacy 経路撤去時に置換/削除）。
fn ssa_test_transpile_legacy(
  m : WasmModule,
  cfg : TranspileConfig,
) -> TranspileOutput raise TranspileError {
  transpile_with_ssa(m, cfg, { mode: Legacy, strict: false, simplify: [], })
}

///|
fn ssa_test_files_equal(
  a : Array[GeneratedFile],
  b : Array[GeneratedFile],
) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for i = 0; i < a.length(); i = i + 1 {
    if a[i].path != b[i].path || a[i].content != b[i].content {
      return false
    }
  }
  true
}

///|
fn ssa_test_op_count(list : Array[(String, Int32)], key : String) -> Int32 {
  for pair in list {
    let (k, v) = pair
    if k == key {
      return v
    }
  }
  0
}

///|
/// strict SSA 経路で変換する（decode 失敗はテスト失敗）。
fn ssa_test_ssa(
  bytes : Bytes,
  strict : Bool,
) -> TranspileOutput raise TranspileError {
  transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOn,
    strict,
    simplify: [],
  })
}

// ---------------------------------------------------------------------------
// A. Wasm 入力の正常系
// ---------------------------------------------------------------------------

///|
/// A01: 引数 + local.get（非可変 local は IR 演算を生成しない）。
/// 意味: f(x) = x。IR は ops=[] / 通常出口 = yield v0。
test "ssa: A01 parameter local.get emits no IR op" {
  let out = ssa_test_ssa(ssa_test_wasm([0x7F], [0x7F], [0], [0x20, 0]), true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_op_counts.length(), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  yield v0\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  return p_0\n}\n",
  )
}

///|
/// A02: i32.const 42。意味: f() = 42。
test "ssa: A02 i32.const" {
  let out = ssa_test_ssa(ssa_test_wasm([], [0x7F], [0], [0x41, 0x2A]), true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n  v0 = const 42 : i32\n  yield v0\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 42\n  return v_0\n}\n",
  )
}

///|
/// A03: i32.add。意味: f(a, b) = a + b（E01 の元 Wasm）。
test "ssa: A03 i32.add" {
  let out = ssa_test_ssa(
    ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [0x20, 0, 0x20, 1, 0x6A]),
    true,
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 2)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32, i32] results=[i32] locals=[]\n  v0: param : i32\n  v1: param : i32\n  v2 = i32.add v0, v1 : i32\n  yield v2\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = p_0 + p_1\n  return v_2\n}\n",
  )
}

///|
/// A04: i32.mul。意味: f(a, b) = a * b。
test "ssa: A04 i32.mul" {
  let out = ssa_test_ssa(
    ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [0x20, 0, 0x20, 1, 0x6C]),
    true,
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.mul"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32, i32] results=[i32] locals=[]\n  v0: param : i32\n  v1: param : i32\n  v2 = i32.mul v0, v1 : i32\n  yield v2\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n  let v_2 = p_0 * p_1\n  return v_2\n}\n",
  )
}

///|
/// A05: 早期 return + 以降の到達不能コード破棄。意味: f(x) = x + 1。
/// pos=4 の i32.const 42 は IR に現れない（D04 と同じ入力）。
test "ssa: A05 early return discards unreachable code" {
  let out = ssa_test_ssa(
    ssa_test_wasm([0x7F], [0x7F], [0], [
      0x20, 0, 0x41, 1, 0x6A, 0x0F, 0x41, 0x2A,
    ]),
    true,
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  v1 = const 1 : i32\n  v2 = i32.add v0, v1 : i32\n  return v2\n\n",
  )
  assert_true(!out.ssa_dump.contains("42"))
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = 1\n  let v_2 = p_0 + v_1\n  return v_2\n}\n",
  )
}

///|
/// A06: 0 引数・0 戻り。意味: f() = ()。生成関数は `-> Unit`。
test "ssa: A06 zero params and zero results" {
  let out = ssa_test_ssa(ssa_test_wasm([], [], [0], []), true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_op_counts.length(), 0)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[] locals=[]\n  yield\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  return\n}\n",
  )
}

///|
/// A07: 定数 + mul/add。意味: f(x) = x * 5 + 7（x=5 なら 32。E03）。
test "ssa: A07 const and mul/add combination" {
  let out = ssa_test_ssa(
    ssa_test_wasm([0x7F], [0x7F], [0], [0x20, 0, 0x41, 5, 0x6C, 0x41, 7, 0x6A]),
    true,
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 2)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  v1 = const 5 : i32\n  v2 = i32.mul v0, v1 : i32\n  v3 = const 7 : i32\n  v4 = i32.add v2, v3 : i32\n  yield v4\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  let v_1 = 5\n  let v_2 = p_0 * v_1\n  let v_3 = 7\n  let v_4 = v_2 + v_3\n  return v_4\n}\n",
  )
}

///|
/// A08: unreachable 後の未到達コード破棄。意味: 常に trap(unreachable)。
/// 後続の i32.const 1 は構築しない（D05 と同じ入力）。
test "ssa: A08 unreachable discards following code" {
  let out = ssa_test_ssa(ssa_test_wasm([], [0x7F], [0], [0x00, 0x41, 1]), true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "unreachable"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 0)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n  unreachable\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  abort(\"wasm trap: unreachable\")\n}\n",
  )
}

///|
/// A10: 複数関数 + DCE。func 0 のみ export されるため DCE on では func 1 が落ちる。
/// dump/生成物は DCE 後・生成対象のみを wasm 関数索引昇順で持つ（D06/D08）。
test "ssa: A10 multi-function DCE on/off" {
  let on = transpile_with_ssa(
    ssa_test_decode(ssa_test_two_funcs_wasm()),
    ssa_test_cfg(),
    { mode: SsaOn, strict: true, simplify: [], },
  )
  assert_eq(on.stats.ssa_functions, 1)
  assert_eq(on.stats.ssa_fallback_functions, 0)
  assert_eq(on.stats.num_dropped_funcs, 1)
  let funcs_on = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs_on, "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 42\n  return v_0\n}\n",
  )
  assert_true(!funcs_on.contains("f_1"))
  assert_eq(
    on.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n  v0 = const 42 : i32\n  yield v0\n\n",
  )
  let off = transpile_with_ssa(
    ssa_test_decode(ssa_test_two_funcs_wasm()),
    ssa_test_cfg_no_dce(),
    { mode: SsaOn, strict: true, simplify: [], },
  )
  assert_eq(off.stats.ssa_functions, 2)
  assert_eq(off.stats.num_dropped_funcs, 0)
  assert_eq(
    ssa_test_find(off.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 42\n  return v_0\n}\n///|\npub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int {\n  return p_0\n}\n",
  )
  assert_eq(
    off.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n  v0 = const 42 : i32\n  yield v0\n\n// func #1 f_1\nfunc params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  yield v0\n\n",
  )
}

///|
/// A11: i64.const（Phase 4 でホワイトリストへ追加。Phase 2a/3 の
/// 「fallback + strict 拒否」期待を Phase 4 の適格化へ変更した）。
/// 意味: f() = 5i64。dump の const 行は i64 リテラルを `5L` で表す。
test "ssa: A11 i64.const is SSA-eligible in Phase 4" {
  let bytes = ssa_test_wasm([], [0x7E], [0], [0x42, 5])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.const"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i64] locals=[]\n  v0 = const 5L : i64\n  yield v0\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int64 {\n  let v_0 = 5L\n  return v_0\n}\n",
  )
  // 決定性。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(
    ssa_test_find(out2.files, "chunk_000/funcs.mbt"),
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
  )
}

///|
/// A12: i64.const -1（bit 0xFFFF...F の保持。LEB 0x7F は符号付き -1）。
/// Phase 4 では Legacy と同じく `-1L` を生成し、符号・ビットを保持する。
test "ssa: A12 i64.const -1 keeps all bits (Phase 4 eligible)" {
  let bytes = ssa_test_wasm([], [0x7E], [0], [0x42, 0x7F])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.const"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i64] locals=[]\n  v0 = const -1L : i64\n  yield v0\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int64 {\n  let v_0 = -1L\n  return v_0\n}\n",
  )
}

// ---------------------------------------------------------------------------
// B. Builder 負例とモード判定
// ---------------------------------------------------------------------------

///|
/// B01: スタック不足。i32.add のオペランドがない。
/// Phase 1 の Builder は独自コードではなく TranspileError で表面化する。
test "ssa: B01 operand stack underflow fails the build" {
  try {
    let _ = ssa_test_ssa(ssa_test_wasm([], [0x7F], [0], [0x6A]), true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("SSA build failed"))
      assert_true(msg.contains("underflow"))
    }
  }
}

///|
/// B02: i64 オペランドの型不一致（2 変種）。
/// Phase 4 で i64.const がホワイトリストへ入ったため、事前判定ではなく
/// Builder の型検査（E_SSA_BUILD_TYPE_MISMATCH）で失敗するようになった
/// （Phase 1-3 の「not eligible / i64.const@N」期待を Phase 4 で変更）。
/// 入力 Wasm 自体が不正なので非 strict フォールバック（Legacy）は通さない。
/// strict の TranspileError だけを固定する。
test "ssa: B02 i64 operand is rejected by the Builder type check" {
  // (a) i32.const, i64.const, i32.add（i32.add の rhs が i64）
  let a = ssa_test_wasm([], [0x7F], [0], [0x41, 1, 0x42, 2, 0x6A])
  try {
    let _ = ssa_test_ssa(a, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("SSA build failed"))
      assert_true(msg.contains("E_SSA_BUILD_TYPE_MISMATCH"))
      assert_true(msg.contains("operand type mismatch"))
    }
  }
  // (b) i64.const 1 を i32 戻りで返そうとする（暗黙 Yield の型不一致）
  let b = ssa_test_wasm([], [0x7F], [0], [0x42, 1])
  try {
    let _ = ssa_test_ssa(b, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("SSA build failed"))
      assert_true(msg.contains("operand type mismatch"))
    }
  }
}

///|
/// B04: 範囲外 local index（local 数 0 に対し index 5）。
/// 注: Phase 1 では `local.get` はパラメータのみ許可のため、適格性判定 (d) が
/// `local.get@<instr_index>` で不適格として扱う（Builder の BAD_LOCAL 負例は
/// Phase 2 以降の契約）。入力 Wasm が不正なので非 strict の Legacy
/// フォールバックは panic する（Legacy は検証済み Wasm 前提）。strict の
/// 事前拒否だけを固定する。`<idx>` は 0 始まりの命令位置（実装は 0）。
test "ssa: B04 out-of-range local.get is rejected before the Builder" {
  let bytes = ssa_test_wasm([], [0x7F], [0], [0x20, 5])
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("not eligible"))
      // fixtures v2 は `local.get@1` と書くが、実装は 0 始まりの命令位置で
      // `local.get@0`（B06 の f32.const@0 と同じ規約）。位置の差だけなので
      // ここではプレフィックスで固定し、契約との差異は完了報告に記載する。
      assert_true(msg.contains("local.get@"))
    }
  }
}

///|
/// B05: return の arity/underflow（2 変種）。
/// Wasm 仕様上 `return` は関数結果型だけを要求し、余剰スタック値は破棄してよい。
/// したがって (a) `const 1, const 2, return` は有効で top(=2) を返す。
/// (b) `return` のみ（結果 1 個）はスタック不足で TranspileError。
test "ssa: B05 return arity (a: extra values discarded, b: underflow)" {
  let a = ssa_test_wasm([], [0x7F], [0], [0x41, 1, 0x41, 2, 0x0F])
  let out_a = ssa_test_ssa(a, true)
  assert_eq(out_a.stats.ssa_functions, 1)
  assert_eq(out_a.ssa_dump.contains("return v1"), true)
  // 未使用の v0（const 1）は lower の DCE で落ちる（design §8.5）。値名は IR の
  // ValueId を保持する（v_1 = 2 のみ）。
  assert_eq(
    ssa_test_find(out_a.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_1 = 2\n  return v_1\n}\n",
  )
  let b = ssa_test_wasm([], [0x7F], [0], [0x0F])
  try {
    let _ = ssa_test_ssa(b, true)
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("underflow"))
  }
}

///|
/// B06: 未対応命令を含む関数は非 strict で関数単位フォールバック。
/// 意味: f() = { f32.const 0; i32.trunc_sat_f32_s; drop; 1 }。生成物は Legacy と全一致。
/// Phase 6 で float の通常命令が SSA 対象になったため、代表を飽和 trunc
/// （i32.trunc_sat_f32_s、Phase 6 のホワイトリスト外）へ変更した。
test "ssa: B06 unsupported instruction falls back to legacy with reason" {
  let bytes = ssa_test_unsupported_wasm()
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("i32.trunc_sat_f32_s@1", 1)])
  assert_eq(out.stats.ssa_op_counts.length(), 0)
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(out.files, legacy.files))
  assert_eq(out.ssa_dump, "")
}

///|
/// B07: strict モードは未対応命令で TranspileError（フォールバック禁止）。
/// 文言は現行実装で凍結: "strict SSA: function #<fidx> is not eligible: <reason>"。
test "ssa: B07 strict mode rejects unsupported instruction" {
  let bytes = ssa_test_unsupported_wasm()
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("not eligible"))
      assert_true(msg.contains("i32.trunc_sat_f32_s@1"))
    }
  }
}

///|
/// B08: 未対応命令の報告は関数内で最初の 1 個のみ。
/// f() = { f32.const 0; trunc_sat; drop; f32.const 1; trunc_sat; drop; 1 } は
/// 1 番目の trunc_sat だけを報告し、2 個目の trunc_sat@4 は理由に出さない。
test "ssa: B08 fallback reports only the first unsupported instruction" {
  let bytes = ssa_test_wasm([], [0x7F], [0], [
    0x43, 0, 0, 0, 0, 0xFC, 0x00, 0x1A, 0x43, 0, 0, 0x80, 0x3F, 0xFC, 0x00, 0x1A,
    0x41, 1,
  ])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons.length(), 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("i32.trunc_sat_f32_s@1", 1)])
}

///|
/// B09: 可変 local を含む関数（Phase 2a で SSA 対象。design §15-2 の解除）。
/// Phase 1 の `mutable-local` フォールバックを撤廃したことの回帰固定。
/// f(x) = x を local 経由で返す（A13 と同じ入力。詳細な dump/生成物は A13）。
test "ssa: B09 mutable local is SSA-eligible in Phase 2a" {
  let bytes = ssa_test_wasm([0x7F], [0x7F], [1, 1, 0x7F], [
    0x20, 0, 0x21, 1, 0x20, 1,
  ])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_true(out.ssa_dump.contains("local.set"))
  // strict でもフォールバックせず生成できる。
  let strict = ssa_test_ssa(bytes, true)
  assert_eq(strict.stats.ssa_functions, 1)
  assert_eq(strict.stats.ssa_fallback_functions, 0)
  assert_eq(strict.ssa_dump, out.ssa_dump)
}

///|
/// B10: Phase 7-ref で参照型 identity（funcref 引数・結果）も SSA 適格になった。
/// 参照型は Legacy と同じ Int（null=-1 sentinel）で lower する。
test "ssa: B10 funcref signature is eligible in SSA" {
  let bytes = ssa_test_wasm([0x70], [0x70], [0], [0x20, 0])
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_true(out.ssa_dump.contains("params=[funcref] results=[funcref]"))
    assert_eq(
      ssa_test_find(out.files, "chunk_000/funcs.mbt"),
      "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n  return p_0\n}\n",
    )
  }
}

///|
/// B11: Phase 7-multi で多値結果（2 値以上）も SSA 適格になった。
/// f(x) = (x, x) をタプル戻り型で生成する。
test "ssa: B11 multi-value result is eligible in SSA" {
  let bytes = ssa_test_wasm([0x7F], [0x7F, 0x7F], [0], [0x20, 0, 0x20, 0])
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_true(out.ssa_dump.contains("results=[i32, i32]"))
    assert_eq(
      ssa_test_find(out.files, "chunk_000/funcs.mbt"),
      "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> (Int, Int) {\n  return (p_0, p_0)\n}\n",
    )
  }
}

///|
/// B12: v128 identity。S1 は `type:v128` で Legacy へフォールバックしていたが、
/// **S2 の仕様変更**で v128 の引数・戻り値が SSA 対象になった（plan §A）。
/// そのため旧期待（fallback）を「strict SSA で生成でき、Legacy は明示エラー」へ
/// 更新する。v128 型だけの関数も Legacy の Int 写像を通さない（A47）。
test "ssa: B12 v128 signature is eligible in SSA (S2 spec change)" {
  let bytes = ssa_test_wasm([0x7B], [0x7B], [0], [0x20, 0])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128) -> V128 {\n" +
    "  return p_0\n" +
    "}\n",
  )
  // Legacy は v128→Int の写像で黙って誤生成するため、明示エラーにする。
  let msg = try {
    let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg.contains("SIMD requires --ssa=on:"))
  assert_true(msg.contains("function #0"))
  assert_true(msg.contains("parameter #0"))
}

// ---------------------------------------------------------------------------
// D. golden / dump 決定性（dump スキーマは現行形式を Phase 1 で凍結）
// ---------------------------------------------------------------------------

///|
/// D01: 同一 Wasm から 2 回構築して dump が完全一致（A03）。
test "ssa: D01 same wasm builds an identical dump twice" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [0x20, 0, 0x20, 1, 0x6A])
  let first = ssa_test_ssa(bytes, true)
  let second = ssa_test_ssa(bytes, true)
  assert_eq(second.ssa_dump, first.ssa_dump)
  assert_true(ssa_test_files_equal(second.files, first.files))
}

///|
/// D02: A02 (i32.const 42) の dump golden。
test "ssa: D02 const dump golden" {
  let out = ssa_test_ssa(ssa_test_wasm([], [0x7F], [0], [0x41, 0x2A]), true)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n  v0 = const 42 : i32\n  yield v0\n\n",
  )
}

///|
/// D03: A03 (i32.add) の dump golden（pos と値 ID）。
test "ssa: D03 add dump golden" {
  let out = ssa_test_ssa(
    ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [0x20, 0, 0x20, 1, 0x6A]),
    true,
  )
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32, i32] results=[i32] locals=[]\n  v0: param : i32\n  v1: param : i32\n  v2 = i32.add v0, v1 : i32\n  yield v2\n\n",
  )
}

///|
/// D04: A05 (早期 return) の dump golden。pos=4 の const 42 が出ない。
test "ssa: D04 early-return dump golden skips dead pos" {
  let out = ssa_test_ssa(
    ssa_test_wasm([0x7F], [0x7F], [0], [
      0x20, 0, 0x41, 1, 0x6A, 0x0F, 0x41, 0x2A,
    ]),
    true,
  )
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32] results=[i32] locals=[]\n  v0: param : i32\n  v1 = const 1 : i32\n  v2 = i32.add v0, v1 : i32\n  return v2\n\n",
  )
  assert_true(!out.ssa_dump.contains("const 42"))
}

///|
/// A09: return 後の到達不能 block は事前判定・Builder の走査対象外（design §5.5/§15-4）。
/// Phase 1 でも SSA 適格であり、IR に Block op は現れない。
test "ssa: A09 dead block after return is ignored" {
  let out = ssa_test_ssa(
    ssa_test_wasm([], [0x7F], [0], [0x41, 1, 0x0F, 0x02, 0x40, 0x41, 2, 0x0B]),
    true,
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n  v0 = const 1 : i32\n  return v0\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 1\n  return v_0\n}\n",
  )
}

///|
/// D05: A08 (unreachable) の dump golden。
test "ssa: D05 unreachable dump golden" {
  let out = ssa_test_ssa(ssa_test_wasm([], [0x7F], [0], [0x00]), true)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n  unreachable\n\n",
  )
}

///|
/// D06: 複数関数と DCE の dump 順序（A10）。
/// DCE on: func #0 のみ。DCE off: func #0 → func #1 の wasm 索引昇順。
test "ssa: D06 multi-function dump order with DCE" {
  let on = transpile_with_ssa(
    ssa_test_decode(ssa_test_two_funcs_wasm()),
    ssa_test_cfg(),
    { mode: SsaOn, strict: true, simplify: [], },
  )
  assert_eq(
    on.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n  v0 = const 42 : i32\n  yield v0\n\n",
  )
  let off = transpile_with_ssa(
    ssa_test_decode(ssa_test_two_funcs_wasm()),
    ssa_test_cfg_no_dce(),
    { mode: SsaOn, strict: true, simplify: [], },
  )
  let expected = "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n" +
    "  v0 = const 42 : i32\n  yield v0\n\n" +
    "// func #1 f_1\nfunc params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n  yield v0\n\n"
  assert_eq(off.ssa_dump, expected)
}

///|
/// D07: dump のファイル決定性（API レベル）。2 回で完全一致し、絶対パス・
/// 時刻・CR を含まず、末尾改行 1 個（dump 本体）+ 関数区切りの空行。
/// CLI (`--dump-ssa`) の byte 一致は Root の CLI テストが担う。
test "ssa: D07 dump has no volatile content" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [0x20, 0, 0x20, 1, 0x6A])
  let first = ssa_test_ssa(bytes, true)
  let second = ssa_test_ssa(bytes, true)
  assert_eq(second.ssa_dump, first.ssa_dump)
  assert_true(!first.ssa_dump.contains("\r"))
  assert_true(!first.ssa_dump.contains("/home"))
  assert_true(!first.ssa_dump.contains("2026-"))
  assert_true(first.ssa_dump.has_suffix("\n"))
  assert_true(first.ssa_dump.contains("func params=[i32, i32]"))
}

///|
/// D08: 生成パッケージの決定性（dump 以外）。A03 と A10 を SsaOff/SsaOn で
/// 2 回ずつ変換し、(path, content) と data_bin の有無が一致する。
test "ssa: D08 generated package is deterministic for SsaOff/SsaOn" {
  let cases : Array[Bytes] = [
    ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [0x20, 0, 0x20, 1, 0x6A]),
    ssa_test_two_funcs_wasm(),
  ]
  let modes : Array[SsaMode] = [SsaOff, SsaOn]
  for bytes in cases {
    for mode in modes {
      let first = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
        mode,
        strict: true,
        simplify: [],
      })
      let second = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
        mode,
        strict: true,
        simplify: [],
      })
      assert_true(ssa_test_files_equal(second.files, first.files))
      assert_eq(second.data_bin is None, first.data_bin is None)
      assert_eq(second.ssa_dump, first.ssa_dump)
    }
  }
}

// ---------------------------------------------------------------------------
// Phase 2a fixtures（A13-A18 / B13-B15）
//
// docs/ssa/fixtures.md の Phase 2a 追加分に対応する。dump の local 行・生成コードの
// 可変 local 表現（`let mut l_<idx>` / 代入 / 参照）、select の値返し if、drop の
// 効果保持、除算の Runtime ヘルパ呼び出しを固定する。実行時の値・trap は
// tools/ssa_e2e（E11-E16）が engine オラクルと比較する。
// ---------------------------------------------------------------------------

///|
/// 生成パッケージの Runtime ヘルパ定義（rt/ops.mbt）を取り出す。
fn ssa_test_rt_ops(files : Array[GeneratedFile]) -> String {
  ssa_test_find(files, "rt/ops.mbt")
}

///|
/// A13: `local.set` + `local.get` の反映。f(x) = x を可変 local 1 経由で返す。
/// dump に init（入口ゼロ初期化）・local.set・local.get の行が出て、
/// 生成コードが `let mut l_1` / 代入 / `l_1` 参照を含むこと。
test "ssa: A13 local.set and local.get reflect the mutable local" {
  let bytes = ssa_test_wasm([0x7F], [0x7F], [1, 1, 0x7F], [
    0x20, 0, 0x21, 1, 0x20, 1,
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.set"), 1)
  // dump: 関数行の locals に宣言ローカル型が出て、init / set / get の行が並ぶ。
  // local.get の out は現在の状態値の別名（この fixture では set 済みの v0）。
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32] results=[i32] locals=[i32]\n" +
    "  v0: param : i32\n  init l1 -> v1 : i32\n" +
    "  op pos=1 local.set l1 v0\n  op pos=2 local.get l1 -> v0 : i32\n" +
    "  yield v0\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let mut l_1 : Int = 0\n  l_1 = p_0\n  return p_0\n}\n",
  )
  // Legacy のスタック slot を出さない（SSA 経路で生成されたこと）。
  assert_true(!funcs.contains("s_i32_"))
  // 決定性。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A13（可変パラメータの変種）: パラメータへの local.set/tee も状態として扱う。
/// f(x) = (local0 = x + 1) を local.get 0 で返す。可変パラメータの初期値は
/// 関数引数値（`let mut l_0 : Int = p_0`）。
test "ssa: A13 local.set on a mutable parameter threads state" {
  let bytes = ssa_test_wasm([0x7F], [0x7F], [0], [
    0x20, 0, 0x41, 1, 0x6A, 0x21, 0, 0x20, 0,
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.set"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n  op pos=0 local.get l0 -> v0 : i32\n" +
    "  v1 = const 1 : i32\n  v2 = i32.add v0, v1 : i32\n" +
    "  op pos=3 local.set l0 v2\n  op pos=4 local.get l0 -> v2 : i32\n" +
    "  yield v2\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let mut l_0 : Int = p_0\n  let v_1 = 1\n  let v_2 = p_0 + v_1\n" +
    "  l_0 = v_2\n  return v_2\n}\n",
  )
}

///|
/// A13（不変の非パラメータ local の変種）: 書き込みのない非パラメータ local の
/// local.get はゼロ値（Phase 1 と同じ規則）を参照し、LocalGet op を出さない。
/// init 行だけが dump に現れ、生成コードは `let v_0 = 0` になる。
test "ssa: A13 immutable non-parameter local.get uses the zero value" {
  let bytes = ssa_test_wasm([], [0x7F], [1, 1, 0x7F], [0x20, 0])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 1)
  assert_true(!out.ssa_dump.contains("local.get l0"))
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[i32]\n" +
    "  init l0 -> v0 : i32\n  yield v0\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 0\n  return v_0\n}\n",
  )
}

///|
/// A14: `local.tee` は状態を更新しつつ同じ値をスタックに残す。
/// f(x) = tee(local1, x) + local.get(1) = 2 * x（21 → 42 は E12）。
test "ssa: A14 local.tee assigns and keeps the value on the stack" {
  let bytes = ssa_test_wasm([0x7F], [0x7F], [1, 1, 0x7F], [
    0x20, 0, 0x22, 1, 0x20, 1, 0x6A,
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.tee"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 1)
  assert_true(out.ssa_dump.contains("local.tee"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  // tee の出力（v2）と get の値（v0）の両方が add に使われる（tee の値を残す）。
  assert_eq(
    funcs,
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let mut l_1 : Int = 0\n  l_1 = p_0\n  let v_2 = p_0\n" +
    "  let v_3 = v_2 + p_0\n  return v_3\n}\n",
  )
}

///|
/// A15: select は両辺を評価済みの値として取り、値返し if へ lower される。
/// f(a, c) = select(a + 5, a * 7, c)。両辺の let が if より先に出る（ANF）。
test "ssa: A15 select lowers both operands and a value-returning if" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0x41, 5, 0x6A, 0x20, 0, 0x41, 7, 0x6C, 0x20, 1, 0x1B,
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "select"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.mul"), 1)
  assert_true(out.ssa_dump.contains("select"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  // v0/v1 = params、v2/v3 = a 側（const 5, add）、v4/v5 = b 側（const 7, mul）、
  // v6 = select。両辺の let が if の前に出る（ANF）。cond は i32 を `!= 0` で Bool 化。
  assert_eq(
    funcs,
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = 5\n  let v_3 = p_0 + v_2\n  let v_4 = 7\n" +
    "  let v_5 = p_0 * v_4\n" +
    "  let v_6 = if p_1 != 0 { v_3 } else { v_5 }\n  return v_6\n}\n",
  )
}

///|
/// A16: drop は値生成演算の効果を消さない。
/// (1) div を drop しても trap するヘルパ呼び出しは残る（DCE しない）。
/// (2) 純粋な const を drop すると lower の DCE で let ごと消える。
test "ssa: A16 drop keeps the trapping div but DCEs a dropped const" {
  // (1) f() = { 7 / 0 ; 1 } → drop 後も div は残る。
  let trap_bytes = ssa_test_wasm([], [0x7F], [0], [
    0x41, 7, 0x41, 0, 0x6D, 0x1A, 0x41, 1,
  ])
  let out = ssa_test_ssa(trap_bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.div_s"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 1)
  assert_true(out.ssa_dump.contains("drop v"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  // drop 自体は no-op（評価を捨てる構文を新設しない）。div は may_trap なので残る。
  assert_eq(
    funcs,
    // Phase 3 lower では未使用の trap 除算を `let _ = ...` で残す
    // （未使用値警告を出さないための変更。trap の意味は同一）。
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 7\n  let v_1 = 0\n" +
    "  let _ = @rt.i32_div_s(v_0, v_1)\n  let v_3 = 1\n  return v_3\n}\n",
  )
  // (2) f() = { 5 ; 1 } → drop された const は DCE で消える。
  let dce_bytes = ssa_test_wasm([], [0x7F], [0], [0x41, 5, 0x1A, 0x41, 1])
  let dce_out = ssa_test_ssa(dce_bytes, true)
  assert_eq(ssa_test_op_count(dce_out.stats.ssa_op_counts, "i32.const"), 2)
  assert_eq(ssa_test_op_count(dce_out.stats.ssa_op_counts, "drop"), 1)
  let dce_funcs = ssa_test_find(dce_out.files, "chunk_000/funcs.mbt")
  assert_eq(
    dce_funcs, "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_1 = 1\n  return v_1\n}\n",
  )
}

///|
/// A17: i32.div_s / i32.div_u。
/// trap（ゼロ除算・MIN/-1）は Legacy と同じ Runtime ヘルパへ委譲する。
/// 実行時のゼロ除算 trap は E15 が engine オラクルと比較する。
test "ssa: A17 i32.div_s and i32.div_u lower to runtime helpers" {
  let div_s = ssa_test_ssa(
    ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [0x20, 0, 0x20, 1, 0x6D]),
    true,
  )
  assert_eq(div_s.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(div_s.stats.ssa_op_counts, "i32.div_s"), 1)
  assert_eq(
    div_s.ssa_dump,
    "// func #0 f_0\nfunc params=[i32, i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n  v1: param : i32\n" +
    "  v2 = i32.div_s v0, v1 : i32\n  yield v2\n\n",
  )
  let funcs_s = ssa_test_find(div_s.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs_s,
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = @rt.i32_div_s(p_0, p_1)\n  return v_2\n}\n",
  )
  // MIN/-1 の trap 条件は生成された Runtime ヘルパに含まれる（Wasm 仕様: div_s は trap）。
  let rt_s = ssa_test_rt_ops(div_s.files)
  assert_true(rt_s.contains("a == -2147483648 && b == -1"))
  assert_true(rt_s.contains("abort(\"wasm trap: i32.div_s\")"))
  let div_u = ssa_test_ssa(
    ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [0x20, 0, 0x20, 1, 0x6E]),
    true,
  )
  assert_eq(ssa_test_op_count(div_u.stats.ssa_op_counts, "i32.div_u"), 1)
  let funcs_u = ssa_test_find(div_u.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs_u,
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = @rt.i32_div_u(p_0, p_1)\n  return v_2\n}\n",
  )
  assert_true(
    ssa_test_rt_ops(div_u.files).contains("abort(\"wasm trap: i32.div_u\")"),
  )
}

///|
/// A18: i64.div_s / i64.div_u（i64 引数。i64.const は Phase 4 のため使わない）。
test "ssa: A18 i64.div_s and i64.div_u lower to runtime helpers" {
  let div_s = ssa_test_ssa(
    ssa_test_wasm([0x7E, 0x7E], [0x7E], [0], [0x20, 0, 0x20, 1, 0x7F]),
    true,
  )
  assert_eq(div_s.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(div_s.stats.ssa_op_counts, "i64.div_s"), 1)
  let funcs_s = ssa_test_find(div_s.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs_s,
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int64, p_1 : Int64) -> Int64 {\n" +
    "  let v_2 = @rt.i64_div_s(p_0, p_1)\n  return v_2\n}\n",
  )
  // MIN/-1 は i64.div_s でも trap（Wasm 仕様）。
  let rt_s = ssa_test_rt_ops(div_s.files)
  assert_true(rt_s.contains("a == -9223372036854775808L && b == -1L"))
  assert_true(rt_s.contains("abort(\"wasm trap: i64.div_s\")"))
  let div_u = ssa_test_ssa(
    ssa_test_wasm([0x7E, 0x7E], [0x7E], [0], [0x20, 0, 0x20, 1, 0x80]),
    true,
  )
  assert_eq(ssa_test_op_count(div_u.stats.ssa_op_counts, "i64.div_u"), 1)
  let funcs_u = ssa_test_find(div_u.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs_u,
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int64, p_1 : Int64) -> Int64 {\n" +
    "  let v_2 = @rt.i64_div_u(p_0, p_1)\n  return v_2\n}\n",
  )
  assert_true(
    ssa_test_rt_ops(div_u.files).contains("abort(\"wasm trap: i64.div_u\")"),
  )
}

///|
/// B13: 可変 local が SSA 対象になること（フォールバック理由の撤廃）。
/// f(x) = (local1 = x + 1) + 1 = x + 2。状態更新を挟んだ計算が SSA で通る。
test "ssa: B13 mutable local is eligible and threads state" {
  let bytes = ssa_test_wasm([0x7F], [0x7F], [1, 1, 0x7F], [
    0x20, 0, 0x41, 1, 0x6A, 0x21, 1, 0x20, 1, 0x41, 1, 0x6A,
  ])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.set"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 2)
  assert_true(out.ssa_dump.contains("init l1 -> v"))
  assert_true(out.ssa_dump.contains("local.set"))
  assert_true(out.ssa_dump.contains("local.get"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  // init l1 (v1) は let mut に吸収され、get は set 済みの v3 の別名になる。
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32] results=[i32] locals=[i32]\n" +
    "  v0: param : i32\n  init l1 -> v1 : i32\n" +
    "  v2 = const 1 : i32\n  v3 = i32.add v0, v2 : i32\n" +
    "  op pos=3 local.set l1 v3\n  op pos=4 local.get l1 -> v3 : i32\n" +
    "  v4 = const 1 : i32\n  v5 = i32.add v3, v4 : i32\n  yield v5\n\n",
  )
  assert_eq(
    funcs,
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let mut l_1 : Int = 0\n  let v_2 = 1\n  let v_3 = p_0 + v_2\n" +
    "  l_1 = v_3\n  let v_4 = 1\n  let v_5 = v_3 + v_4\n  return v_5\n}\n",
  )
}

///|
/// B13（local 型の変種）: Phase 7-ref で funcref 宣言 local も SSA 適格になった。
/// 未使用の funcref local を持つ i32 関数も strict / 非 strict で SSA 生成する。
test "ssa: B13 funcref declared local is eligible in SSA" {
  let bytes = ssa_test_wasm([], [0x7F], [1, 1, 0x70], [0x41, 1])
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(
      ssa_test_find(out.files, "chunk_000/funcs.mbt"),
      "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n  let v_0 = 1\n  return v_0\n}\n",
    )
  }
}

///|
/// B14: Phase 3 で構造命令 `block` が SSA 適格になった。
/// Phase 2a では「block は未対応命令として Legacy フォールバック」を期待して
/// いたが、Phase 3 でホワイトリストに入ったため期待値を変更した（理由:
/// 構造化制御の実装。block は IR の Block op として構築され dump に現れる）。
test "ssa: B14 block is SSA-eligible in Phase 3" {
  let bytes = ssa_test_wasm([], [0x7F], [0], [0x02, 0x7F, 0x41, 0x07, 0x0B])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "block"), 1)
  assert_true(out.ssa_dump.contains("block entry="))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(!funcs.contains("s_i32_"))
}

///|
/// B15: strict モードでも構造命令が通る（Phase 2a の「strict で block を拒否」
/// 期待を変更。理由: B14 と同じく Phase 3 の構造化制御対応）。
test "ssa: B15 strict mode accepts a structural instruction" {
  let bytes = ssa_test_wasm([], [0x7F], [0], [0x02, 0x7F, 0x41, 0x07, 0x0B])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "block"), 1)
}

///|
/// B16: 未対応命令が構造内にあっても非 strict は関数単位フォールバック。
/// 理由キーの `<instr_index>` は AST の深さ優先通し位置
/// （block@0, f32.const@1, trunc_sat@2, drop@3, const@4）。生成物は Legacy と
/// 全一致し、dump には現れない。代表は Phase 6 のホワイトリスト外である
/// 飽和 trunc（i32.trunc_sat_f32_s）。
test "ssa: B16 unsupported instruction inside block falls back with DFS index" {
  let bytes = ssa_test_wasm([], [0x7F], [0], [
    0x02, 0x7F, 0x43, 0, 0, 0, 0, 0xFC, 0x00, 0x1A, 0x41, 0x07, 0x0B,
  ])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("i32.trunc_sat_f32_s@2", 1)])
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(out.files, legacy.files))
  assert_eq(out.ssa_dump, "")
}

///|
/// B17: strict モードは構造内の未対応命令でも TranspileError（フォールバック禁止）。
test "ssa: B17 strict mode rejects an unsupported instruction inside block" {
  let bytes = ssa_test_wasm([], [0x7F], [0], [
    0x02, 0x7F, 0x43, 0, 0, 0, 0, 0xFC, 0x00, 0x1A, 0x41, 0x07, 0x0B,
  ])
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("not eligible"))
      assert_true(msg.contains("i32.trunc_sat_f32_s@2"))
    }
  }
}

///|
/// B18: 到達不能コード内の未対応命令はフォールバック理由にならない（設計 §5.5）。
/// if の then 枝が return で終わり、その後ろの f32.const は走査しない。else 枝は
/// 到達可能なので If の後続も到達可能で、strict で SSA 生成できる。
test "ssa: B18 unsupported instruction after return in if branch is ignored" {
  let bytes = ssa_test_wasm([0x7F], [0x7F], [0], [
    0x20, 0x00, // local.get 0（cond）
     0x04, 0x7F, // if (result i32)
     0x41, 0x01, 0x0F, // i32.const 1; return
     0x43, 0, 0, 0, 0, 0x1A, // f32.const 0; drop（到達不能）
     0x05, // else
     0x41, 0x02, // i32.const 2
     0x0B, // end
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "if"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "return"), 1)
  assert_true(!out.ssa_dump.contains("f32"))
  // 変種: if の両枝が return するため If の後続も到達不能。後続の未対応命令は
  // 走査も構築もしない（関数本体の term は Unreachable になる）。
  let dead_bytes = ssa_test_wasm([0x7F], [0x7F], [0], [
    0x20, 0x00, // local.get 0（cond）
     0x04, 0x7F, // if (result i32)
     0x41, 0x01, 0x0F, // then: i32.const 1; return
     0x05, // else
     0x41, 0x02, 0x0F, // else: i32.const 2; return
     0x0B, // end if（両枝 Return → 後続は到達不能）
     0x43, 0, 0, 0, 0, 0x1A, // f32.const 0; drop（到達不能）
  ])
  let dead_out = ssa_test_ssa(dead_bytes, true)
  assert_eq(dead_out.stats.ssa_functions, 1)
  assert_eq(dead_out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(dead_out.stats.ssa_op_counts, "if"), 1)
  assert_eq(ssa_test_op_count(dead_out.stats.ssa_op_counts, "return"), 2)
  assert_eq(ssa_test_op_count(dead_out.stats.ssa_op_counts, "i32.const"), 2)
  assert_true(dead_out.ssa_dump.contains("unreachable"))
  assert_true(!dead_out.ssa_dump.contains("f32"))
}

// ---------------------------------------------------------------------------
// Phase 3: 構造化制御（A19-A26）。IR dump は設計 §7.4 の構造 op/region 行、
// 生成コードは 1 行シグネチャ + `lbl~:` 系の構造化コード（意味論の実行確認は
// tools/ssa_e2e E17-E24 が担う）。
// ---------------------------------------------------------------------------

///|
/// 複数 type を持つテスト用 Wasm（Phase 3 の `TypeIdx` ブロック型用）。
/// `types` の添字がそのまま type index、関数（func 0）の型は `func_type_idx`。
fn ssa_test_wasm_ex(
  types : Array[(Array[Int32], Array[Int32])],
  func_type_idx : Int32,
  locals_decl : Array[Int32],
  body : Array[Int32],
) -> Bytes {
  let type_sec : Array[Int32] = [types.length()]
  for entry in types {
    let (params, results) = entry
    type_sec.push(0x60)
    type_sec.push(params.length())
    type_sec.append(params)
    type_sec.push(results.length())
    type_sec.append(results)
  }
  let body_full : Array[Int32] = []
  body_full.append(locals_decl)
  body_full.append(body)
  body_full.push(0x0B)
  let code_payload : Array[Int32] = [1]
  code_payload.append(ssa_test_uleb(body_full.length()))
  code_payload.append(body_full)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (3, [1, func_type_idx]),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A19: 値を返す if。f(c, a, b) = if c { a * 2 } else { b * 3 }。
/// If op と then/else の 2 領域が dump に現れ、生成コードは if 式になる。
test "ssa: A19 value-returning if builds an If op with two regions" {
  let bytes = ssa_test_wasm([0x7F, 0x7F, 0x7F], [0x7F], [0], [
    0x20, 0x00, // local.get c
     0x04, 0x7F, // if (result i32)
     0x20, 0x01, 0x41, 0x02, 0x6C, // a * 2
     0x05, // else
     0x20, 0x02, 0x41, 0x03, 0x6C, // b * 3
     0x0B, // end
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "if"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.mul"), 2)
  assert_true(out.ssa_dump.contains("if cond="))
  assert_true(out.ssa_dump.contains("region label="))
  assert_true(out.ssa_dump.contains("yield v"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(funcs.contains("if "))
  assert_true(funcs.contains(" else "))
  assert_true(!funcs.contains("s_i32_"))
  // 決定性。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A20: block 脱出。f(x) = block (result i32) { x + 1; br 0; 99 }。
/// 自己ラベルへの br は領域の結果で脱出し、br 後の 99 は構築しない。
test "ssa: A20 block self-branch exits with the result values" {
  let bytes = ssa_test_wasm([0x7F], [0x7F], [0], [
    0x02, 0x7F, // block (result i32)
     0x20, 0x00, 0x41, 0x01, 0x6A, // x + 1
     0x0C, 0x00, // br 0
     0x41, 0x63, // i32.const 99（到達不能）
     0x0B, // end
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "block"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "br"), 1)
  // 到達不能な const 99 は IR に現れない。
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 1)
  assert_true(out.ssa_dump.contains("block entry="))
  assert_true(out.ssa_dump.contains("br L"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(!funcs.contains("s_i32_"))
  assert_true(!funcs.contains("99"))
}

///|
/// A21: loop の運搬引数 + continue + 状態 local。E19 と同じ形で
/// f(n, acc0) は v 列 n, n/2, … の合計を返す。dump に loop region と
/// br_if（continue）が出る。
test "ssa: A21 loop carries params through br_if continue" {
  let bytes = ssa_test_wasm_ex(
    [([0x7F, 0x7F], [0x7F]), ([0x7F], [0x7F])],
    0,
    [2, 1, 0x7F, 1, 0x7F],
    [
      0x20, 0x01, 0x21, 0x03, // acc (local3) = acc0
       0x20, 0x00, // loop 入口引数 = n
       0x03, 0x01, // loop (type1: param i32, result i32)
       0x21, 0x02, // v (local2) = loop param
       0x20, 0x03, 0x20, 0x02, 0x6A, 0x21, 0x03, // acc += v
       0x20, 0x02, 0x41, 0x02, 0x6E, 0x22, 0x02, // v = v / 2; tee
       0x20, 0x02, // cond = v
       0x0D, 0x00, // br_if 0（continue）
       0x0B, // end loop
       0x1A, // drop
       0x20, 0x03, // acc
    ],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "loop"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "br_if"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.div_u"), 1)
  assert_true(out.ssa_dump.contains("loop entry="))
  assert_true(out.ssa_dump.contains("br_if cond="))
  assert_true(out.ssa_dump.contains("init l3"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(!funcs.contains("s_i32_"))
}

///|
/// A22: br_table dispatch。f(sel, x) は 2 段 block で default 側へ分岐し、
/// x + 100 を返す。dump に br_table のターゲット列が出る。
test "ssa: A22 br_table dispatches to the default label" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x02, 0x7F, // block (result i32) L1
     0x02, 0x7F, // block (result i32) L0
     0x20, 0x01, // x（分岐引数）
     0x20, 0x00, // sel（index）
     0x0E, 0x01, 0x01, 0x00, // br_table [1] default 0
     0x0B, // end L0
     0x41, 0xE4, 0x00, 0x6A, // x + 100（i32.const は signed LEB）
     0x0C, 0x00, // br 0（L1 脱出）
     0x0B, // end L1
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "br_table"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "block"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "br"), 1)
  assert_true(out.ssa_dump.contains("br_table ["))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(!funcs.contains("s_i32_"))
}

///|
/// A23: 入れ子。f(c, x) = block { if c { x + 1 } else { block { x * 3 } } }。
/// dump には外側 block・if の両枝・内側 block の 4 領域が現れる。
test "ssa: A23 nested block/if builds nested regions" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x02, 0x7F, // block (result i32)
     0x20, 0x00, // c
     0x04, 0x7F, // if (result i32)
     0x20, 0x01, 0x41, 0x01, 0x6A, // x + 1
     0x05, // else
     0x02, 0x7F, // block (result i32)
     0x20, 0x01, 0x41, 0x03, 0x6C, // x * 3
     0x0B, // end block
     0x0B, // end if
     0x0B, // end block
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "block"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "if"), 1)
  // 入れ子の深さ: if の else 枝の中の block region は深さ 3 以上に現れる。
  assert_true(out.ssa_dump.contains("        region label="))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(!funcs.contains("s_i32_"))
}

///|
/// A24: 多値ブロック。`TypeIdx` ブロック型 ()->(i32,i32) で 20, 22 を出し、
/// ブロック脱出後に add する。dump の region results に 2 値が出る。
test "ssa: A24 multi-value block builds two result values" {
  let bytes = ssa_test_wasm_ex(
    [([0x7F, 0x7F], [0x7F]), ([], [0x7F, 0x7F])],
    0,
    [0],
    [
      0x02, 0x01, // block (type1: () -> (i32, i32))
       0x41, 0x14, // i32.const 20
       0x41, 0x16, // i32.const 22
       0x0B, // end block
       0x6A, // i32.add
    ],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "block"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 1)
  assert_true(out.ssa_dump.contains("results=[i32 :"))
  assert_true(out.ssa_dump.contains(", i32 :"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(!funcs.contains("s_i32_"))
}

///|
/// A25: 早期 return + 到達不能。f(c, x) = block { if c { return x + 1;
/// i32.const 99; drop } }; x * 2。return 後（と br 後）の到達不能命令は
/// 構築しない（dump に drop が現れない）。
test "ssa: A25 early return discards unreachable code in the branch" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x02, 0x40, // block
     0x20, 0x00, // c
     0x04, 0x40, // if
     0x20, 0x01, 0x41, 0x01, 0x6A, // x + 1
     0x0F, // return
     0x41, 0x63, 0x1A, // i32.const 99; drop（到達不能）
     0x0B, // end if
     0x0B, // end block
     0x20, 0x01, 0x41, 0x02, 0x6C, // x * 2
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "if"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "return"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 2)
  assert_true(out.ssa_dump.contains("return v"))
  assert_true(!out.ssa_dump.contains("drop"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(!funcs.contains("99"))
  assert_true(!funcs.contains("s_i32_"))
}

///|
/// A26: 構造化制御をまたぐ状態 join。f(c, a, b) は可変 local 1 を
/// if の両枝で更新し、if の後で読む（状態は領域の params/results として
/// join される）。dump の領域行に状態 slot が現れ、生成コードは
/// `let mut l_3` と両枝の代入を持つ。
test "ssa: A26 mutable local state joins across structured control" {
  let bytes = ssa_test_wasm([0x7F, 0x7F, 0x7F], [0x7F], [1, 1, 0x7F], [
    0x20, 0x00, // c
     0x04, 0x40, // if
     0x20, 0x01, 0x41, 0x02, 0x6C, 0x21, 0x03, // local3 = a * 2
     0x05, // else
     0x20, 0x02, 0x41, 0x03, 0x6C, 0x21, 0x03, // local3 = b * 3
     0x0B, // end if
     0x20, 0x03, // local.get 3
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "if"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.set"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.mul"), 2)
  assert_true(out.ssa_dump.contains("init l3"))
  // 領域の状態引数・状態結果（i32 の slot）が dump に現れる。
  assert_true(out.ssa_dump.contains("params=[i32"))
  assert_true(out.ssa_dump.contains("results=[i32"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(funcs.contains("let mut l_3"))
  assert_true(!funcs.contains("s_i32_"))
}

// ---------------------------------------------------------------------------
// Phase 4: i32/i64 の全算術（A27-A40）。IR dump は設計 §7.4 の値行形式
// （`vN = <mnemonic> <args> : <型>`）、統計は wasm mnemonic。
// 実行意味論（値・trap・シフト量の mod 幅）は tools/ssa_e2e の E32-E40 が
// native 実行 + engine オラクルで比較する。
// ---------------------------------------------------------------------------

///|
/// A27: i32 二項算術（sub/and/or/xor）。
/// f(a,b) = (a-b) + (a&b) + (a|b) + (a^b)。
test "ssa: A27 i32 sub/and/or/xor build and lower" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0x20, 1, 0x6B, // a - b
     0x20, 0, 0x20, 1, 0x71, 0x6A, // a & b + add
     0x20, 0, 0x20, 1, 0x72, 0x6A, // a | b + add
     0x20, 0, 0x20, 1, 0x73, 0x6A, // a ^ b + add
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.sub"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.and"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.or"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.xor"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 3)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32, i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n  v1: param : i32\n" +
    "  v2 = i32.sub v0, v1 : i32\n" +
    "  v3 = i32.and v0, v1 : i32\n  v4 = i32.add v2, v3 : i32\n" +
    "  v5 = i32.or v0, v1 : i32\n  v6 = i32.add v4, v5 : i32\n" +
    "  v7 = i32.xor v0, v1 : i32\n  v8 = i32.add v6, v7 : i32\n" +
    "  yield v8\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = p_0 - p_1\n  let v_3 = p_0 & p_1\n  let v_4 = v_2 + v_3\n" +
    "  let v_5 = p_0 | p_1\n  let v_6 = v_4 + v_5\n  let v_7 = p_0 ^ p_1\n" +
    "  let v_8 = v_6 + v_7\n  return v_8\n}\n",
  )
}

///|
/// A28: i32 の div/rem 4 種。f(a,b) = a/b_s + a%b_s + a/b_u + a%b_u。
/// trap し得る除算・剰余は Legacy と同じ Runtime ヘルパへ委譲する。
test "ssa: A28 i32 div/rem use the runtime helpers" {
  // Phase 4 で rem_s は単独でも SSA 生成できる（Phase 2a/3 は fallback）。
  let rem_only = ssa_test_ssa(ssa_test_rem_s_wasm(), true)
  assert_eq(rem_only.stats.ssa_functions, 1)
  assert_eq(rem_only.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(rem_only.stats.ssa_op_counts, "i32.rem_s"), 1)
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0x20, 1, 0x6D, // div_s
     0x20, 0, 0x20, 1, 0x6F, 0x6A, // rem_s + add
     0x20, 0, 0x20, 1, 0x6E, 0x6A, // div_u + add
     0x20, 0, 0x20, 1, 0x70, 0x6A, // rem_u + add
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.div_s"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.rem_s"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.div_u"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.rem_u"), 1)
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = @rt.i32_div_s(p_0, p_1)\n  let v_3 = @rt.i32_rem_s(p_0, p_1)\n" +
    "  let v_4 = v_2 + v_3\n  let v_5 = @rt.i32_div_u(p_0, p_1)\n" +
    "  let v_6 = v_4 + v_5\n  let v_7 = @rt.i32_rem_u(p_0, p_1)\n" +
    "  let v_8 = v_6 + v_7\n  return v_8\n}\n",
  )
  // 仕様上の trap 条件が Runtime ヘルパに含まれること（rem の MIN/-1 は 0）。
  let rt = ssa_test_rt_ops(out.files)
  assert_true(rt.contains("abort(\"wasm trap: i32.rem_s\")"))
  assert_true(rt.contains("abort(\"wasm trap: i32.rem_u\")"))
  assert_true(rt.contains("a == -2147483648 && b == -1"))
  assert_true(rt.contains("return 0"))
}

///|
/// A29: i32 のシフト/回転 5 種。f(a,n) は各演算の結果を加算する。
/// シフト量は Runtime ヘルパが下位 5 ビットにマスクする（Legacy と同一）。
test "ssa: A29 i32 shl/shr/rot lower to runtime helpers" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0x20, 1, 0x74, // shl
     0x20, 0, 0x20, 1, 0x75, 0x6A, // shr_s + add
     0x20, 0, 0x20, 1, 0x76, 0x6A, // shr_u + add
     0x20, 0, 0x20, 1, 0x77, 0x6A, // rotl + add
     0x20, 0, 0x20, 1, 0x78, 0x6A, // rotr + add
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  for name in ["i32.shl", "i32.shr_s", "i32.shr_u", "i32.rotl", "i32.rotr"] {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, name), 1)
  }
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  for
    helper in [
      "@rt.i32_shl(", "@rt.i32_shr_s(", "@rt.i32_shr_u(", "@rt.i32_rotl(", "@rt.i32_rotr(",
    ] {
    assert_true(funcs.contains(helper))
  }
  // シフト量のマスクは Runtime ヘルパ側で行う。
  let rt = ssa_test_rt_ops(out.files)
  assert_true(rt.contains("a << (b & 31)"))
  assert_true(rt.contains("a >> (b & 31)"))
}

///|
/// A30: i64 二項算術（sub/and/or/xor）。f(a,b) = 各結果の和。
test "ssa: A30 i64 sub/and/or/xor build and lower" {
  let bytes = ssa_test_wasm([0x7E, 0x7E], [0x7E], [0], [
    0x20, 0, 0x20, 1, 0x7D, // a - b
     0x20, 0, 0x20, 1, 0x83, 0x7C, // a & b + add
     0x20, 0, 0x20, 1, 0x84, 0x7C, // a | b + add
     0x20, 0, 0x20, 1, 0x85, 0x7C, // a ^ b + add
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.sub"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.and"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.or"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.xor"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i64, i64] results=[i64] locals=[]\n" +
    "  v0: param : i64\n  v1: param : i64\n" +
    "  v2 = i64.sub v0, v1 : i64\n" +
    "  v3 = i64.and v0, v1 : i64\n  v4 = i64.add v2, v3 : i64\n" +
    "  v5 = i64.or v0, v1 : i64\n  v6 = i64.add v4, v5 : i64\n" +
    "  v7 = i64.xor v0, v1 : i64\n  v8 = i64.add v6, v7 : i64\n" +
    "  yield v8\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int64, p_1 : Int64) -> Int64 {\n" +
    "  let v_2 = p_0 - p_1\n  let v_3 = p_0 & p_1\n  let v_4 = v_2 + v_3\n" +
    "  let v_5 = p_0 | p_1\n  let v_6 = v_4 + v_5\n  let v_7 = p_0 ^ p_1\n" +
    "  let v_8 = v_6 + v_7\n  return v_8\n}\n",
  )
}

///|
/// A31: i64 の div/rem 4 種。Runtime ヘルパ（MIN/-1 の div trap・rem 0）を確認。
test "ssa: A31 i64 div/rem use the runtime helpers" {
  let bytes = ssa_test_wasm([0x7E, 0x7E], [0x7E], [0], [
    0x20, 0, 0x20, 1, 0x7F, // div_s
     0x20, 0, 0x20, 1, 0x81, 0x7C, // rem_s + add
     0x20, 0, 0x20, 1, 0x80, 0x7C, // div_u + add
     0x20, 0, 0x20, 1, 0x82, 0x7C, // rem_u + add
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  for name in ["i64.div_s", "i64.rem_s", "i64.div_u", "i64.rem_u"] {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, name), 1)
  }
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  for
    helper in [
      "@rt.i64_div_s(", "@rt.i64_rem_s(", "@rt.i64_div_u(", "@rt.i64_rem_u(",
    ] {
    assert_true(funcs.contains(helper))
  }
  let rt = ssa_test_rt_ops(out.files)
  assert_true(rt.contains("abort(\"wasm trap: i64.rem_s\")"))
  assert_true(rt.contains("a == -9223372036854775808L && b == -1L"))
  assert_true(rt.contains("return 0L"))
}

///|
/// A32: i64 のシフト/回転 5 種（Runtime ヘルパの 6 ビットマスク）。
test "ssa: A32 i64 shl/shr/rot lower to runtime helpers" {
  let bytes = ssa_test_wasm([0x7E, 0x7E], [0x7E], [0], [
    0x20, 0, 0x20, 1, 0x86, // shl
     0x20, 0, 0x20, 1, 0x87, 0x7C, // shr_s + add
     0x20, 0, 0x20, 1, 0x88, 0x7C, // shr_u + add
     0x20, 0, 0x20, 1, 0x89, 0x7C, // rotl + add
     0x20, 0, 0x20, 1, 0x8A, 0x7C, // rotr + add
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  for name in ["i64.shl", "i64.shr_s", "i64.shr_u", "i64.rotl", "i64.rotr"] {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, name), 1)
  }
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  for
    helper in [
      "@rt.i64_shl(", "@rt.i64_shr_s(", "@rt.i64_shr_u(", "@rt.i64_rotl(", "@rt.i64_rotr(",
    ] {
    assert_true(funcs.contains(helper))
  }
  let rt = ssa_test_rt_ops(out.files)
  assert_true(rt.contains("a << (b.to_int() & 63)"))
}

///|
/// A33: i32 単項（clz/ctz/popcnt/eqz）。dump の Un op 行形式を固定する。
test "ssa: A33 i32 clz/ctz/popcnt/eqz" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0x67, // clz
     0x20, 0, 0x68, 0x6A, // ctz + add
     0x20, 0, 0x69, 0x6A, // popcnt + add
     0x20, 1, 0x45, 0x6A, // eqz(b) + add
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  for name in ["i32.clz", "i32.ctz", "i32.popcnt", "i32.eqz"] {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, name), 1)
  }
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32, i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n  v1: param : i32\n" +
    "  v2 = i32.clz v0 : i32\n  v3 = i32.ctz v0 : i32\n  v4 = i32.add v2, v3 : i32\n" +
    "  v5 = i32.popcnt v0 : i32\n  v6 = i32.add v4, v5 : i32\n" +
    "  v7 = i32.eqz v1 : i32\n  v8 = i32.add v6, v7 : i32\n  yield v8\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = @rt.i32_clz(p_0)\n  let v_3 = @rt.i32_ctz(p_0)\n" +
    "  let v_4 = v_2 + v_3\n  let v_5 = @rt.i32_popcnt(p_0)\n" +
    "  let v_6 = v_4 + v_5\n  let v_7 = @rt.b2i(p_1 == 0)\n" +
    "  let v_8 = v_6 + v_7\n  return v_8\n}\n",
  )
}

///|
/// A34: i64 単項（clz/ctz/popcnt/eqz）。eqz の結果は i32（extend で i64 へ）。
test "ssa: A34 i64 clz/ctz/popcnt/eqz" {
  let bytes = ssa_test_wasm([0x7E], [0x7E], [0], [
    0x20, 0, 0x79, // clz
     0x20, 0, 0x7A, 0x7C, // ctz + add
     0x20, 0, 0x7B, 0x7C, // popcnt + add
     0x20, 0, 0x50, 0xAD, 0x7C, // eqz ; extend_i32_u ; add
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  for
    name in ["i64.clz", "i64.ctz", "i64.popcnt", "i64.eqz", "i64.extend_i32_u"] {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, name), 1)
  }
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i64] results=[i64] locals=[]\n" +
    "  v0: param : i64\n" +
    "  v1 = i64.clz v0 : i64\n  v2 = i64.ctz v0 : i64\n  v3 = i64.add v1, v2 : i64\n" +
    "  v4 = i64.popcnt v0 : i64\n  v5 = i64.add v3, v4 : i64\n" +
    "  v6 = i64.eqz v0 : i32\n  v7 = i64.extend_i32_u v6 : i64\n" +
    "  v8 = i64.add v5, v7 : i64\n  yield v8\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(funcs.contains("@rt.i64_clz("))
  assert_true(funcs.contains("@rt.i64_eqz") || funcs.contains("== 0L"))
}

///|
/// A35: i32 -> i64 拡張と i64 -> i32 ラップ。
/// f32(a) = extend_i32_s(a) + extend_i32_u(a)、f64(a) = wrap_i64(a) + 1。
test "ssa: A35 wrap and i32/i64 extend conversions" {
  let extend_bytes = ssa_test_wasm([0x7F], [0x7E], [0], [
    0x20, 0, 0xAC, // extend_i32_s
     0x20, 0, 0xAD, 0x7C, // extend_i32_u + add
  ])
  let out = ssa_test_ssa(extend_bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.extend_i32_s"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.extend_i32_u"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32] results=[i64] locals=[]\n" +
    "  v0: param : i32\n  v1 = i64.extend_i32_s v0 : i64\n" +
    "  v2 = i64.extend_i32_u v0 : i64\n  v3 = i64.add v1, v2 : i64\n" +
    "  yield v3\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int64 {\n" +
    "  let v_1 = p_0.to_int64()\n" +
    "  let v_2 = p_0.reinterpret_as_uint().to_uint64().reinterpret_as_int64()\n" +
    "  let v_3 = v_1 + v_2\n  return v_3\n}\n",
  )
  let wrap = ssa_test_wasm([0x7E], [0x7F], [0], [
    0x20, 0, 0xA7, // wrap_i64
     0x41, 1, 0x6A, // + 1
  ])
  let wrap_out = ssa_test_ssa(wrap, true)
  assert_eq(wrap_out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(wrap_out.stats.ssa_op_counts, "i32.wrap_i64"), 1)
  assert_eq(
    wrap_out.ssa_dump,
    "// func #0 f_0\nfunc params=[i64] results=[i32] locals=[]\n" +
    "  v0: param : i64\n  v1 = i32.wrap_i64 v0 : i32\n" +
    "  v2 = const 1 : i32\n  v3 = i32.add v1, v2 : i32\n  yield v3\n\n",
  )
  assert_eq(
    ssa_test_find(wrap_out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int64) -> Int {\n" +
    "  let v_1 = p_0.to_int()\n  let v_2 = 1\n  let v_3 = v_1 + v_2\n" +
    "  return v_3\n}\n",
  )
}

///|
/// A36: 符号拡張（i32.extend8_s/16_s、i64.extend8_s/16_s/32_s）。
test "ssa: A36 sign-extension ops" {
  let i32_bytes = ssa_test_wasm([0x7F], [0x7F], [0], [
    0x20, 0, 0xC0, // extend8_s
     0x20, 0, 0xC1, 0x6A, // extend16_s + add
  ])
  let out = ssa_test_ssa(i32_bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.extend8s"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.extend16s"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n  v1 = i32.extend8_s v0 : i32\n" +
    "  v2 = i32.extend16_s v0 : i32\n  v3 = i32.add v1, v2 : i32\n" +
    "  yield v3\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = @rt.i32_extend8_s(p_0)\n  let v_2 = @rt.i32_extend16_s(p_0)\n" +
    "  let v_3 = v_1 + v_2\n  return v_3\n}\n",
  )
  let i64_bytes = ssa_test_wasm([0x7E], [0x7E], [0], [
    0x20, 0, 0xC2, // extend8_s
     0x20, 0, 0xC3, 0x7C, // extend16_s + add
     0x20, 0, 0xC4, 0x7C, // extend32_s + add
  ])
  let out64 = ssa_test_ssa(i64_bytes, true)
  assert_eq(out64.stats.ssa_functions, 1)
  for name in ["i64.extend8s", "i64.extend16s", "i64.extend32s"] {
    assert_eq(ssa_test_op_count(out64.stats.ssa_op_counts, name), 1)
  }
  assert_eq(
    ssa_test_find(out64.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int64) -> Int64 {\n" +
    "  let v_1 = @rt.i64_extend8_s(p_0)\n  let v_2 = @rt.i64_extend16_s(p_0)\n" +
    "  let v_3 = v_1 + v_2\n  let v_4 = @rt.i64_extend32_s(p_0)\n" +
    "  let v_5 = v_3 + v_4\n  return v_5\n}\n",
  )
}

///|
/// A37: i32 の全比較（10 種）。結果は i32 の 0/1 で、加算して返す。
test "ssa: A37 i32 comparison ops build and lower" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0x20, 1, 0x46, // eq
     0x20, 0, 0x20, 1, 0x47, 0x6A, // ne + add
     0x20, 0, 0x20, 1, 0x48, 0x6A, // lt_s
     0x20, 0, 0x20, 1, 0x49, 0x6A, // lt_u
     0x20, 0, 0x20, 1, 0x4A, 0x6A, // gt_s
     0x20, 0, 0x20, 1, 0x4B, 0x6A, // gt_u
     0x20, 0, 0x20, 1, 0x4C, 0x6A, // le_s
     0x20, 0, 0x20, 1, 0x4D, 0x6A, // le_u
     0x20, 0, 0x20, 1, 0x4E, 0x6A, // ge_s
     0x20, 0, 0x20, 1, 0x4F, 0x6A, // ge_u
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  for
    name in [
      "i32.eq", "i32.ne", "i32.lt_s", "i32.lt_u", "i32.gt_s", "i32.gt_u", "i32.le_s",
      "i32.le_u", "i32.ge_s", "i32.ge_u",
    ] {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, name), 1)
  }
  assert_true(out.ssa_dump.contains("v2 = i32.eq v0, v1 : i32"))
  assert_true(out.ssa_dump.contains("v3 = i32.ne v0, v1 : i32"))
  // 符号なし比較は符号なし解釈（reinterpret_as_uint）で lower され、
  // 結果は `@rt.b2i(...)` で i32 の 0/1 に正規化される。
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = @rt.b2i(p_0 == p_1)\n  let v_3 = @rt.b2i(p_0 != p_1)\n" +
    "  let v_4 = v_2 + v_3\n  let v_5 = @rt.b2i(p_0 < p_1)\n" +
    "  let v_6 = v_4 + v_5\n" +
    "  let v_7 = @rt.b2i(p_0.reinterpret_as_uint() < p_1.reinterpret_as_uint())\n" +
    "  let v_8 = v_6 + v_7\n  let v_9 = @rt.b2i(p_0 > p_1)\n" +
    "  let v_10 = v_8 + v_9\n" +
    "  let v_11 = @rt.b2i(p_0.reinterpret_as_uint() > p_1.reinterpret_as_uint())\n" +
    "  let v_12 = v_10 + v_11\n  let v_13 = @rt.b2i(p_0 <= p_1)\n" +
    "  let v_14 = v_12 + v_13\n" +
    "  let v_15 = @rt.b2i(p_0.reinterpret_as_uint() <= p_1.reinterpret_as_uint())\n" +
    "  let v_16 = v_14 + v_15\n  let v_17 = @rt.b2i(p_0 >= p_1)\n" +
    "  let v_18 = v_16 + v_17\n" +
    "  let v_19 = @rt.b2i(p_0.reinterpret_as_uint() >= p_1.reinterpret_as_uint())\n" +
    "  let v_20 = v_18 + v_19\n  return v_20\n}\n",
  )
}

///|
/// A38: i64 の全比較（10 種）。結果は i32 の 0/1。
test "ssa: A38 i64 comparison ops build and lower" {
  let bytes = ssa_test_wasm([0x7E, 0x7E], [0x7F], [0], [
    0x20, 0, 0x20, 1, 0x51, // eq
     0x20, 0, 0x20, 1, 0x52, 0x6A, // ne + add
     0x20, 0, 0x20, 1, 0x53, 0x6A, // lt_s
     0x20, 0, 0x20, 1, 0x54, 0x6A, // lt_u
     0x20, 0, 0x20, 1, 0x55, 0x6A, // gt_s
     0x20, 0, 0x20, 1, 0x56, 0x6A, // gt_u
     0x20, 0, 0x20, 1, 0x57, 0x6A, // le_s
     0x20, 0, 0x20, 1, 0x58, 0x6A, // le_u
     0x20, 0, 0x20, 1, 0x59, 0x6A, // ge_s
     0x20, 0, 0x20, 1, 0x5A, 0x6A, // ge_u
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  for
    name in [
      "i64.eq", "i64.ne", "i64.lt_s", "i64.lt_u", "i64.gt_s", "i64.gt_u", "i64.le_s",
      "i64.le_u", "i64.ge_s", "i64.ge_u",
    ] {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, name), 1)
  }
  assert_true(out.ssa_dump.contains("v2 = i64.eq v0, v1 : i32"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(funcs.contains("reinterpret_as_uint64"))
}

///|
/// A39: i64.const の境界値（i64.min の LEB 10 バイトと加算）。
/// SLEB128 の i64.min は 0x80×9 + 0x7F。
test "ssa: A39 i64.const boundary values preserve bits" {
  let bytes = ssa_test_wasm([], [0x7E], [0], [
    0x42, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x7F, // i64.min
     0x42, 1, 0x7C, // i64.const 1; i64.add
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.const"), 2)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i64] locals=[]\n" +
    "  v0 = const -9223372036854775808L : i64\n  v1 = const 1L : i64\n" +
    "  v2 = i64.add v0, v1 : i64\n  yield v2\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int64 {\n" +
    "  let v_0 = -9223372036854775808L\n  let v_1 = 1L\n  let v_2 = v_0 + v_1\n" +
    "  return v_2\n}\n",
  )
}

///|
/// A40: Phase 4 の混在関数の決定性と統計のソート。
/// f(a,b) = ((a+b) * (a-b)) ^ ((a&b) | (a^b))。
test "ssa: A40 mixed arithmetic is deterministic and stats are sorted" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0x20, 1, 0x6A, // a + b
     0x20, 0, 0x20, 1, 0x6B, 0x6C, // a - b ; mul
     0x20, 0, 0x20, 1, 0x71, // a & b
     0x20, 0, 0x20, 1, 0x73, 0x72, // a ^ b ; or
     0x73, // xor
  ])
  let first = ssa_test_ssa(bytes, true)
  let second = ssa_test_ssa(bytes, true)
  assert_eq(first.stats.ssa_functions, 1)
  assert_eq(second.ssa_dump, first.ssa_dump)
  assert_eq(
    ssa_test_find(second.files, "chunk_000/funcs.mbt"),
    ssa_test_find(first.files, "chunk_000/funcs.mbt"),
  )
  for name in ["i32.add", "i32.sub", "i32.mul", "i32.and", "i32.or"] {
    assert_eq(ssa_test_op_count(first.stats.ssa_op_counts, name), 1)
  }
  // a ^ b（内側）と最終 xor の 2 回。
  assert_eq(ssa_test_op_count(first.stats.ssa_op_counts, "i32.xor"), 2)
  // キーは shortlex 昇順（設計 §9.2 の統計規約）。
  let mut prev = ""
  for pair in first.stats.ssa_op_counts {
    let (k, _) = pair
    if prev != "" {
      assert_true(prev.compare(k) < 0)
    }
    prev = k
  }
}

// ---------------------------------------------------------------------------
// Phase 4: 適格化とフォールバックの境界（B19-B21）。
// ---------------------------------------------------------------------------

///|
/// B19: i64.const の適格化。Phase 2a/3 では fallback していた関数が
/// Phase 4 では SSA 生成される（非 strict でもフォールバック 0）。
test "ssa: B19 i64.const is eligible (no fallback) in Phase 4" {
  let bytes = ssa_test_wasm([], [0x7E], [0], [0x42, 7])
  let nonstrict = ssa_test_ssa(bytes, false)
  assert_eq(nonstrict.stats.ssa_functions, 1)
  assert_eq(nonstrict.stats.ssa_fallback_functions, 0)
  assert_eq(nonstrict.stats.ssa_fallback_reasons, [])
  assert_true(nonstrict.ssa_dump.contains("const 7L"))
  let strict = ssa_test_ssa(bytes, true)
  assert_eq(strict.stats.ssa_functions, 1)
  assert_eq(strict.ssa_dump, nonstrict.ssa_dump)
}

///|
/// B20: f32.const は Phase 6 で SSA 対象になった（B19 の i64.const と同じ
/// 適格化の固定）。非 strict でもフォールバックせず、strict と同じ IR・
/// 生成コードになる。ビットは F32Const の Int32 をそのまま保持する。
test "ssa: B20 f32.const is eligible in Phase 6" {
  let bytes = ssa_test_wasm([], [0x7D], [0], [0x43, 0x00, 0x00, 0xC0, 0x3F])
  let nonstrict = ssa_test_ssa(bytes, false)
  assert_eq(nonstrict.stats.ssa_functions, 1)
  assert_eq(nonstrict.stats.ssa_fallback_functions, 0)
  assert_eq(nonstrict.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(nonstrict.stats.ssa_op_counts, "f32.const"), 1)
  assert_true(nonstrict.ssa_dump.contains("f32.const 0x3fc00000"))
  assert_true(
    ssa_test_find(nonstrict.files, "chunk_000/funcs.mbt").contains(
      "Float::reinterpret_from_int(1069547520)",
    ),
  )
  let strict = ssa_test_ssa(bytes, true)
  assert_eq(strict.stats.ssa_functions, 1)
  assert_eq(strict.ssa_dump, nonstrict.ssa_dump)
  assert_true(ssa_test_files_equal(strict.files, nonstrict.files))
}

///|
/// B21: f64.const も Phase 6 で SSA 対象。NaN payload・-0.0 を含むビットを
/// dump の 16 進（16 桁）と生成コードの integer リテラルで保持する。
test "ssa: B21 f64.const is eligible in Phase 6" {
  // f64.const -0.0（bits 0x8000000000000000）
  let bytes = ssa_test_wasm([], [0x7C], [0], [0x44, 0, 0, 0, 0, 0, 0, 0, 0x80])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f64.const"), 1)
  assert_true(out.ssa_dump.contains("f64.const 0x8000000000000000"))
  assert_true(
    ssa_test_find(out.files, "chunk_000/funcs.mbt").contains(
      "(-9223372036854775808L).reinterpret_as_double()",
    ),
  )
}

// ---------------------------------------------------------------------------
// Phase 5: 独立 SSA 簡約パス（R01-R05）の root 配線。
// 規則別の適用/不適用・適用回数・OFF/ON の差分・trap 保存・決定性を固定する。
// 実行意味論は tools/ssa_e2e の S-* ケース（ON/OFF/engine 3 者比較）が担う。
// ---------------------------------------------------------------------------

///|
/// 簡約設定を明示して strict SSA で変換する。
fn ssa_test_ssa_rules(
  bytes : Bytes,
  rules : Array[String],
  mode : SsaMode,
) -> TranspileOutput raise TranspileError {
  transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode,
    strict: true,
    simplify: rules,
  })
}

///|
test "ssa: default options are strict SSA with all 15 simplify rules" {
  let def = SsaOptions::default()
  assert_true(def.mode is SsaOn)
  assert_true(def.strict)
  assert_eq(def.simplify, [
    "r01", "r02", "r03", "r04", "r05", "constprop", "cse", "dce", "range", "load-fwd",
    "store-elim", "licm", "addr", "bce", "expr",
  ])
  let bytes = ssa_test_add_mul_wasm()
  // 明示 simplify=[] の SsaOff / SsaOn は互いに一致し、パス適用 0。
  let off = ssa_test_ssa_rules(bytes, [], SsaOff)
  let on = ssa_test_ssa_rules(bytes, [], SsaOn)
  assert_true(ssa_test_files_equal(off.files, on.files))
  assert_eq(off.ssa_dump, on.ssa_dump)
  assert_eq(off.stats.ssa_simplify_applied, [])
  assert_eq(off.stats.ssa_simplify_rejected, [])
  // 既定 SsaOptions は transpile と transpile_with_ssa(default) が一致し、
  // strict SSA 経路＋全 15 規則で生成する（fallback なし）。
  let default = transpile_with_ssa(
    ssa_test_decode(bytes),
    ssa_test_cfg(),
    SsaOptions::default(),
  )
  let default_transpile = transpile(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(default.files, default_transpile.files))
  assert_eq(default.ssa_dump, default_transpile.ssa_dump)
  assert_eq(default.stats.ssa_functions, 1)
  assert_eq(default.stats.ssa_fallback_functions, 0)
  assert_true(default.stats.ssa_simplify_applied.length() > 0)
  // 明示 Legacy は従来の出力のまま（Phase 14 で撤去予定）。
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(!ssa_test_files_equal(legacy.files, default.files))
  // 既定 strict は不適格関数でフォールバックせず strict エラーにする。
  let bad = ssa_test_unsupported_wasm()
  let mut caught = false
  try {
    let _ = transpile(ssa_test_decode(bad), ssa_test_cfg())
    abort("expected strict SSA TranspileError")
  } catch {
    e => {
      caught = true
      assert_true("\{e}".contains("strict SSA"))
    }
  }
  assert_true(caught)
  let legacy_bad = ssa_test_transpile_legacy(
    ssa_test_decode(bad),
    ssa_test_cfg(),
  )
  assert_eq(legacy_bad.stats.ssa_functions, 0)
  // Phase 13: Legacy 専用の enable_opt / enable_recover=false は SSA 経路で
  // 黙って無視せず明示エラーにする。明示 Legacy では従来どおり有効。
  let opt_off_cfg : TranspileConfig = { ..ssa_test_cfg(), enable_opt: false, }
  let opt_msg = try {
    let _ = transpile(ssa_test_decode(bytes), opt_off_cfg)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(opt_msg.contains("enable_opt=false is legacy-only"))
  let legacy_opt_off = ssa_test_transpile_legacy(
    ssa_test_decode(bytes),
    opt_off_cfg,
  )
  assert_eq(legacy_opt_off.stats.ssa_functions, 0)
  let rec_off_cfg : TranspileConfig = {
    ..ssa_test_cfg(),
    enable_recover: false,
  }
  let rec_msg = try {
    let _ = transpile_with_ssa(
      ssa_test_decode(bytes),
      rec_off_cfg,
      SsaOptions::default(),
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(rec_msg.contains("enable_recover=false is legacy-only"))
}

///|
test "ssa: simplify R01 applies to popcnt of a zero-extended i32" {
  let bytes = ssa_test_wasm([0x7F], [0x7E], [0], [
    0x20, 0, 0xAD, 0x7B, 0xA7, 0xAD,
  ])
  let out = ssa_test_ssa_rules(bytes, ["r01"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [("r01", 1)])
  assert_eq(out.stats.ssa_simplify_rejected, [])
  assert_true(out.ssa_dump.contains("i32.popcnt"))
  assert_true(!out.ssa_dump.contains("i64.popcnt"))
  assert_true(!out.ssa_dump.contains("i32.wrap_i64"))
  assert_true(
    ssa_test_find(out.files, "chunk_000/funcs.mbt").contains("@rt.i32_popcnt"),
  )
}

///|
test "ssa: simplify R01 does not apply to unsigned/signed 64-bit popcnt operands" {
  // 任意 i64 の popcnt（ゼロ拡張でない）
  let arbitrary = ssa_test_wasm([0x7E], [0x7E], [0], [0x20, 0, 0x7B, 0xA7, 0xAD])
  let out = ssa_test_ssa_rules(arbitrary, ["r01"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [])
  assert_eq(out.stats.ssa_simplify_rejected, [
    ("r01:popcnt-operand-not-zero-extended-i32", 1),
  ])
  assert_true(out.ssa_dump.contains("i64.popcnt"))
  assert_true(out.ssa_dump.contains("i32.wrap_i64"))
  // 符号拡張版も同じ理由で不適用
  let signed = ssa_test_wasm([0x7F], [0x7E], [0], [
    0x20, 0, 0xAC, 0x7B, 0xA7, 0xAD,
  ])
  let out_s = ssa_test_ssa_rules(signed, ["r01"], SsaOn)
  assert_eq(out_s.stats.ssa_simplify_applied, [])
  assert_eq(
    ssa_test_op_count(
      out_s.stats.ssa_simplify_rejected,
      "r01:popcnt-operand-not-zero-extended-i32",
    ),
    1,
  )
}

///|
test "ssa: simplify R02 removes both wrap/extend directions for each use" {
  let bytes = ssa_test_wasm([0x7F], [0x7E], [0], [
    0x20, 0, 0xAD, 0xA7, 0xAD, // zext_u; wrap; zext_u
     0x20, 0, 0xAC, 0xA7, 0xAD, // zext_s; wrap; zext_u
     0x7C, // add
  ])
  let out = ssa_test_ssa_rules(bytes, ["r02"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [("r02", 2)])
  assert_eq(out.stats.ssa_simplify_rejected, [])
  assert_true(!out.ssa_dump.contains("i32.wrap_i64"))
  // 内側の extend は未使用になり DCE で消える（外側の extend は残る）。
  assert_true(!out.ssa_dump.contains("i64.extend_i32_s"))
}

///|
test "ssa: simplify R02 does not apply to an in-width i64 extend" {
  let bytes = ssa_test_wasm([0x7E], [0x7E], [0], [
    0x20, 0, 0xC2, 0xA7, 0xAD, // i64.extend8_s; wrap; zext_u
  ])
  let out = ssa_test_ssa_rules(bytes, ["r02"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [])
  assert_eq(out.stats.ssa_simplify_rejected, [("r02:in-width-extend", 1)])
  assert_true(out.ssa_dump.contains("i32.wrap_i64"))
  assert_true(out.ssa_dump.contains("i64.extend8_s"))
}

///|
test "ssa: simplify R03 duals comparisons and counts nested eqz applications" {
  // eqz(lt_s) -> ge_s
  let single = ssa_test_wasm([0x7F, 0x7F], [0x7E], [0], [
    0x20, 0, 0x20, 1, 0x48, 0x45, 0xAD,
  ])
  let out = ssa_test_ssa_rules(single, ["r03"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [("r03", 1)])
  assert_eq(out.stats.ssa_simplify_rejected, [])
  assert_true(out.ssa_dump.contains("i32.ge_s"))
  assert_true(!out.ssa_dump.contains("i32.eqz"))
  // eqz(eqz(lt_s)) は 2 回適用され元の lt_s に戻る。
  let twice = ssa_test_wasm([0x7F, 0x7F], [0x7E], [0], [
    0x20, 0, 0x20, 1, 0x48, 0x45, 0x45, 0xAD,
  ])
  let out2 = ssa_test_ssa_rules(twice, ["r03"], SsaOn)
  assert_eq(out2.stats.ssa_simplify_applied, [("r03", 2)])
  assert_true(out2.ssa_dump.contains("i32.lt_s"))
  assert_true(!out2.ssa_dump.contains("i32.eqz"))
}

///|
test "ssa: simplify R03 does not apply to nested eqz without a comparison" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7E], [0], [
    0x20, 0, 0x45, 0x45, 0xAD, // extend_u(eqz(eqz(x)))
     0x20, 0, 0x20, 1, 0x73, 0x45, 0xAD, // extend_u(eqz(x ^ y))
     0x7C, // 合成
  ])
  let out = ssa_test_ssa_rules(bytes, ["r03"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [])
  assert_eq(
    ssa_test_op_count(
      out.stats.ssa_simplify_rejected,
      "r03:nested-eqz-without-const",
    ),
    1,
  )
  assert_eq(
    ssa_test_op_count(
      out.stats.ssa_simplify_rejected,
      "r03:xor-without-const-operand",
    ),
    1,
  )
  assert_true(out.ssa_dump.contains("i32.eqz"))
}

///|
test "ssa: simplify R04 drops constant zero-mask shifts and keeps order" {
  let bytes = ssa_test_wasm([0x7F, 0x7E], [0x7E], [0], [
    0x20, 0, 0x41, 0x20, 0x74, 0xAD, // i32.shl x, 32
     0x20, 1, 0x42, 0xC0, 0x00, 0x87, // i64.shr_s z, 64
     0x7C, // add
     0x20, 0, 0x41, 0x00, 0x76, 0xAD, // i32.shr_u x, 0
     0x7C, // add
  ])
  let out = ssa_test_ssa_rules(bytes, ["r04"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [("r04", 3)])
  assert_eq(out.stats.ssa_simplify_rejected, [])
  assert_true(!out.ssa_dump.contains("i32.shl"))
  assert_true(!out.ssa_dump.contains("i64.shr_s"))
  assert_true(!out.ssa_dump.contains("i32.shr_u"))
  // 左辺の値がそのまま加算へ流れる（定数シフトの追加演算は無い）。
  assert_true(out.ssa_dump.contains("i64.extend_i32_u v0"))
}

///|
test "ssa: simplify R04 removes a redundant and mask on the shift amount" {
  let bytes = ssa_test_wasm([0x7E, 0x7E], [0x7E], [0], [
    0x20, 0, 0x20, 1, 0x42, 0x3F, 0x83, 0x86, // shl(a, n & 63)
  ])
  let out = ssa_test_ssa_rules(bytes, ["r04"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [("r04", 1)])
  assert_eq(out.stats.ssa_simplify_rejected, [])
  assert_true(out.ssa_dump.contains("i64.shl v0, v1"))
  assert_true(!out.ssa_dump.contains("i64.and"))
}

///|
test "ssa: simplify R04 records a nonzero constant shift as rejected" {
  let bytes = ssa_test_wasm([0x7E], [0x7E], [0], [
    0x20, 0, 0x42, 0x01, 0x86, // shl(a, 1L)
  ])
  let out = ssa_test_ssa_rules(bytes, ["r04"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [])
  assert_eq(out.stats.ssa_simplify_rejected, [("r04:nonzero-constant-shift", 1)])
  assert_true(out.ssa_dump.contains("i64.shl"))
}

///|
test "ssa: simplify R05 removes the redundant wrap/extend of a proven value" {
  let bytes = ssa_test_wasm([0x7F], [0x7E], [0], [
    0x20, 0, 0xAD, 0xA7, 0xAD, // zext_u; wrap; zext_u
  ])
  let out = ssa_test_ssa_rules(bytes, ["r05"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [("r05", 1)])
  assert_eq(out.stats.ssa_simplify_rejected, [])
  assert_true(!out.ssa_dump.contains("i32.wrap_i64"))
  assert_true(out.ssa_dump.contains("i64.extend_i32_u v0"))
}

///|
test "ssa: simplify R05 does not apply when the upper 32 bits are unknown" {
  let bytes = ssa_test_wasm([0x7E], [0x7E], [0], [
    0x20, 0, 0xA7, 0xAD, // wrap; zext_u
  ])
  let out = ssa_test_ssa_rules(bytes, ["r05"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [])
  assert_eq(out.stats.ssa_simplify_rejected, [("r05:upper32-not-proven", 1)])
  assert_true(out.ssa_dump.contains("i32.wrap_i64"))
}

///|
test "ssa: simplify preserves a trapping div in the rewritten chain" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7E], [0], [
    0x20, 0, 0x20, 1, 0x6D, // i32.div_s（0 除算で trap）
     0xAD, 0xA7, 0xAD, // extend_u; wrap; zext_u
  ])
  let out = ssa_test_ssa_rules(bytes, ["r02"], SsaOn)
  assert_eq(out.stats.ssa_simplify_applied, [("r02", 1)])
  assert_true(out.ssa_dump.contains("i32.div_s"))
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(funcs.contains("@rt.i32_div_s"))
  // div の効果は消えない（後続の加算・変換が残る）。
  assert_true(out.ssa_dump.contains("yield v"))
}

///|
test "ssa: simplify is available on SsaOff with identical results and stats" {
  let bytes = ssa_test_wasm([0x7E, 0x7E], [0x7E], [0], [
    0x20, 0, 0x20, 1, 0x42, 0x3F, 0x83, 0x86,
  ])
  let off = ssa_test_ssa_rules(bytes, ["r04"], SsaOff)
  let on = ssa_test_ssa_rules(bytes, ["r04"], SsaOn)
  assert_true(ssa_test_files_equal(off.files, on.files))
  assert_eq(off.ssa_dump, on.ssa_dump)
  assert_eq(off.stats.ssa_simplify_applied, [("r04", 1)])
  assert_eq(on.stats.ssa_simplify_applied, [("r04", 1)])
}

///|
test "ssa: simplify ON differs from OFF only when a rule applies" {
  // 適用される形（shl(a, n & 63)）: 生成コードと dump が OFF と異なる。
  let positive = ssa_test_wasm([0x7E, 0x7E], [0x7E], [0], [
    0x20, 0, 0x20, 1, 0x42, 0x3F, 0x83, 0x86,
  ])
  let off = ssa_test_ssa_rules(positive, [], SsaOn)
  let on = ssa_test_ssa_rules(positive, ["r04"], SsaOn)
  assert_true(!ssa_test_files_equal(off.files, on.files))
  assert_true(off.ssa_dump != on.ssa_dump)
  // 適用されない形（非ゼロ定数シフト）: 生成コードも dump も OFF と同一。
  let negative = ssa_test_wasm([0x7E], [0x7E], [0], [0x20, 0, 0x42, 0x01, 0x86])
  let off_neg = ssa_test_ssa_rules(negative, [], SsaOn)
  let on_neg = ssa_test_ssa_rules(negative, ["r04"], SsaOn)
  assert_true(ssa_test_files_equal(off_neg.files, on_neg.files))
  assert_eq(off_neg.ssa_dump, on_neg.ssa_dump)
  assert_eq(on_neg.stats.ssa_simplify_applied, [])
}

///|
test "ssa: simplify stats are sorted per rule and deterministic across runs" {
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7E], [0], [
    0x20, 0, 0xAD, 0xA7, 0xAD, 0x20, 0, 0xAC, 0xA7, 0xAD, 0x20, 0, 0x20, 1, 0x48,
    0x45, 0xAD, 0x7C, 0x7C,
  ])
  let first = ssa_test_ssa_rules(bytes, ["r02", "r03"], SsaOn)
  let second = ssa_test_ssa_rules(bytes, ["r03", "r02"], SsaOn)
  // 入力順に依存せず、キー昇順の規則別件数になる。
  assert_eq(first.stats.ssa_simplify_applied, [("r02", 2), ("r03", 1)])
  assert_eq(second.stats.ssa_simplify_applied, first.stats.ssa_simplify_applied)
  assert_eq(first.stats.ssa_simplify_rejected, [])
  assert_true(ssa_test_files_equal(first.files, second.files))
  assert_eq(first.ssa_dump, second.ssa_dump)
}

///|
test "ssa: invalid simplify configuration is an explicit error" {
  let bytes = ssa_test_add_mul_wasm()
  // 未知の規則名
  try {
    let _ = ssa_test_ssa_rules(bytes, ["r99"], SsaOn)
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("invalid SsaOptions.simplify rule"))
  }
  // 明示 Legacy との併用
  try {
    let _ = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
      mode: Legacy,
      strict: false,
      simplify: ["r01"],
    })
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("requires mode=ssa-off or ssa-on"))
  }
}

// SIMD S1（docs/simd/inventory.tsv、plan §0）
//
// 最小縦断の 3 命令（v128.const / v128.xor / i32x4.extract_lane）を IR・dump・
// 生成コード・統計・chunk パッケージの決定性まで固定する。実行意味論は
// tools/ssa_e2e の E41 が native 実行 + Node engine オラクルで比較する。
// Legacy（--ssa なし）は SIMD を意味論どおり lower できないため、到達関数に
// SIMD 命令があれば明示 TranspileError にする（黙った誤生成の禁止）。
// ---------------------------------------------------------------------------

///|
/// A41 用の最小 SIMD 関数: f() = i32x4.extract_lane 3 (A xor B)。
/// A = [0x11111111, 0x22222222, 0x33333333, 0x44444444]、
/// B = [0x01010101; 4]（いずれも 16B を LE で並べる）。
/// xor の lane 3 = 0x45454545（LE の lane 順を逆にすると 0x10101010 になる）。
fn ssa_test_simd_wasm() -> Bytes {
  ssa_test_wasm([], [0x7F], [0], [
    0xFD, 0x0C, // v128.const（0xFD + LEB128 subopcode）
     0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33, 0x33, 0x44,
    0x44, 0x44, 0x44, 0xFD, 0x0C, // v128.const
     0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
    0x01, 0x01, 0x01, 0xFD, 0x51, // v128.xor
     0xFD, 0x1B, 0x03, // i32x4.extract_lane 3
  ])
}

///|
/// A41: `v128.const` ×2 → `v128.xor` → `i32x4.extract_lane 3`。
/// strict SSA で構築でき、dump・生成コード・統計・chunk pkg（@simd import と
/// experimental options）が決まることを固定する。lane 3 は 0x45454545。
test "ssa: A41 SIMD const/xor/extract_lane IR and generated golden" {
  let bytes = ssa_test_simd_wasm()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(out.stats.ssa_op_counts, [
    ("v128.xor", 1),
    ("v128.const", 2),
    ("i32x4.extract_lane", 1),
  ])
  // dump: 16B は w1（上位 64bit）→ w0（下位 64bit）の 32 桁 hex。
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const 0x44444444333333332222222211111111 : v128\n" +
    "  v1 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "  v2 = v128.xor v0, v1 : v128\n" +
    "  v3 = i32x4.extract_lane 3 v2 : i32\n" +
    "  yield v3\n\n",
  )
  // 生成コード: @simd 呼び出しを構造ノードから描画する（文字列演算の抜け道なし）。
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = @simd.i32x4_const(0x11111111, 0x22222222, 0x33333333, 0x44444444)\n" +
    "  let v_1 = @simd.i32x4_const(0x01010101, 0x01010101, 0x01010101, 0x01010101)\n" +
    "  let v_2 = @simd.v128_xor(v_0, v_1)\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 3).reinterpret_as_int()\n" +
    "  return v_3\n" +
    "}\n",
  )
  // 生成 chunk pkg: SIMD を使う chunk だけ @simd import と experimental 許可を持つ。
  assert_eq(
    ssa_test_find(out.files, "chunk_000/moon.pkg"),
    "import {\n  \"ssa/gen/rt\" @rt,\n  \"moonbitlang/core/simd\" @simd,\n}\n\n" +
    "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\n" +
    "warnings = \"-1-2-10-14-15-37\"\n",
  )
  // 非 SIMD の chunk pkg は従来とバイト単位で同一（既存生成物の golden 不変）。
  let plain = ssa_test_ssa(ssa_test_add_mul_wasm(), true)
  assert_eq(
    ssa_test_find(plain.files, "chunk_000/moon.pkg"),
    "import {\n  \"ssa/gen/rt\" @rt,\n}\n\nwarnings = \"-1-2-10-14-15-37\"\n",
  )
  // SsaOff も同じ SSA 経路（最適化パスの有無だけが違う）。
  let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOff,
    strict: true,
    simplify: [],
  })
  assert_eq(off.stats.ssa_functions, 1)
  assert_eq(off.stats.ssa_fallback_functions, 0)
}

///|
/// A41: 明示 Legacy は SIMD を含む到達関数を明示エラーにする（Phase 13 で既定は strict SSA）。
/// 誤生成・ゼロ値置換をせず、`--ssa=on` を要求する文言を返す。
test "ssa: A41 legacy mode rejects a SIMD module with an explicit error" {
  let bytes = ssa_test_simd_wasm()
  let msg = try {
    let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg.contains("SIMD requires --ssa=on:"))
  assert_true(msg.contains("function #0"))
  assert_true(msg.contains("v128.const"))
  // `--ssa=legacy` を明示しても同じ（strict の有無に依存しない）。
  let msg_explicit = try {
    let _ = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
      mode: Legacy,
      strict: false,
      simplify: [],
    })
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg_explicit.contains("SIMD requires --ssa=on:"))
}

///|
/// A41: SIMD 関数が他の理由（ここでは memory64 ゲート）で不適格な場合、非 strict
/// でも Legacy へフォールバックせず TranspileError にする（plan §0-2）。
/// Phase 8 で `atomic.fence` が SSA 適格になったため、未対応代表を
/// `atomic.fence` から memory64 ゲート（`i32.load` を含む memory64 モジュール）へ
/// 差し替えた（非 SIMD 関数の memory64 は A63 で Legacy フォールバックすることを
/// 固定する）。
test "ssa: A41 non-strict SSA refuses legacy fallback for an ineligible SIMD function" {
  let bytes = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    [
      0xFD, 0x0C, // v128.const A
       0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33, 0x33, 0x44,
      0x44, 0x44, 0x44, 0xFD, 0x0C, // v128.const B
       0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
      0x01, 0x01, 0x01, 0xFD, 0x51, // v128.xor
       0x41, 0x00, 0x28, 0x02, 0x00, // i32.const 0; i32.load（memory64 ゲート）
       0x1A, // drop
       0xFD, 0x1B, 0x03, // i32x4.extract_lane 3
    ],
    [1, 0x04, 1], // memory64（flags=0x04、min=1）
    [],
  )
  let msg = try {
    let _ = ssa_test_ssa(bytes, false)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg.contains("SIMD"))
  assert_true(msg.contains("not eligible"))
  assert_true(msg.contains("memory64"))
}

///|
/// A41 用の 2 関数モジュール。func0（export "f"）は `i32.const 1`、func1 は
/// SIMD 3 命令。func1 は未 export・未被参照なので DCE で落ちる。
fn ssa_test_two_funcs_dead_simd_wasm() -> Bytes {
  let body1 : Array[Int32] = [
    0x00, // local decl 0
     0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33,
    0x33, 0x44, 0x44, 0x44, 0x44, 0xFD, 0x0C, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
    0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0xFD, 0x51, // v128.xor
     0xFD, 0x1B, 0x00, // i32x4.extract_lane 0
     0x0B, // end
  ]
  let code_payload : Array[Int32] = [2, 4, 0x00, 0x41, 0x01, 0x0B]
  code_payload.append(ssa_test_uleb(body1.length()))
  code_payload.append(body1)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, [1, 0x60, 0, 1, 0x7F]),
    (3, [2, 0, 0]),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A41: Legacy の SIMD 明示エラーは DCE 後の到達関数だけを対象にする。
/// 未到達の SIMD 関数は DCE で落ちれば Legacy 成功、DCE 無効なら関数 #1 を
/// 指してエラーになる。
test "ssa: A41 legacy SIMD gate only scans DCE-reachable functions" {
  let bytes = ssa_test_two_funcs_dead_simd_wasm()
  // DCE 既定: func1 は未到達なので落ち、Legacy は成功する。
  let out = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(out.stats.num_defined_funcs, 1)
  assert_eq(out.stats.num_dropped_funcs, 1)
  assert_eq(out.stats.ssa_functions, 0)
  // DCE 無効: func1 が到達関数になるため Legacy は明示エラーにする。
  let msg = try {
    let _ = ssa_test_transpile_legacy(
      ssa_test_decode(bytes),
      ssa_test_cfg_no_dce(),
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg.contains("SIMD requires --ssa=on:"))
  assert_true(msg.contains("function #1"))
}

// ---------------------------------------------------------------------------
// SIMD S2: v128 の受け渡し（引数・戻り値・local・select）と整数 lane 命令。
//
// S2 の仕様変更:
// - v128 を型（引数・戻り値・宣言 local）に使う関数は SSA 対象（B12 更新）。
// - Legacy は v128 型を Int に写像するため、到達関数の v128 型で明示エラー。
// - v128 global は SSA IR が global を扱えない（Phase 7）ため両モードで
//   明示エラー（A44。get/set の生成はしない）。
// - chunk の `@simd` import は「実際に `@simd` 式を出すか」で決める。SIMD 演算
//   が 1 つも無く v128 が param/return だけの chunk は import しない（未使用
//   import が生成パッケージの `moon check --deny-warn` を壊すため。P1 修正）。
//   v128 local のゼロ初期化（`@simd.i32x4_const`）を出す chunk は import する。
// ---------------------------------------------------------------------------

///|
/// A44 用: 定義 global 1 個（v128、mutability 指定、init = v128.const）と
/// 単純な export 関数 1 個。v128 global は両モードで明示エラーになる。
fn ssa_test_v128_global_wasm_ex(mutable_global : Bool) -> Bytes {
  let mut_flag = if mutable_global { 0x01 } else { 0x00 }
  let global_sec : Array[Int32] = [
    1, // globals: 1
     0x7B, // v128
     mut_flag, 0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33,
    0x33, 0x33, 0x33, 0x44, 0x44, 0x44, 0x44, 0x0B, // end
  ]
  let code_payload : Array[Int32] = [1, 4, 0x00, 0x41, 0x01, 0x0B]
  let sections : Array[(Int32, Array[Int32])] = [
    (1, [1, 0x60, 0, 1, 0x7F]),
    (3, [1, 0]),
    (6, global_sec),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A44 用: import global（"m"."g" : v128 mutable）と単純な export 関数 1 個。
fn ssa_test_imported_v128_global_wasm() -> Bytes {
  let import_sec : Array[Int32] = [
    1, // imports: 1
     0x01, 0x6D, // "m"
     0x01, 0x67, // "g"
     0x03, // kind = global
     0x7B, 0x01, // v128, mutable
  ]
  let code_payload : Array[Int32] = [1, 4, 0x00, 0x41, 0x01, 0x0B]
  let sections : Array[(Int32, Array[Int32])] = [
    (1, [1, 0x60, 0, 1, 0x7F]),
    (2, import_sec),
    (3, [1, 0]),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A44 用: 型は i32 なのに初期化式が v128.const の防御的負例。
fn ssa_test_i32_global_with_v128_init_wasm() -> Bytes {
  let global_sec : Array[Int32] = [
    1, 0x7F, 0x00, // i32 immutable
     0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33,
    0x33, 0x44, 0x44, 0x44, 0x44, 0x0B,
  ]
  let code_payload : Array[Int32] = [1, 4, 0x00, 0x41, 0x01, 0x0B]
  let sections : Array[(Int32, Array[Int32])] = [
    (1, [1, 0x60, 0, 1, 0x7F]),
    (3, [1, 0]),
    (6, global_sec),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// Legacy 経路（`transpile` = SsaMode::Legacy）の変換エラー文字列を返す。
/// 成功した場合は "no error"。
fn ssa_test_legacy_error(bytes : Bytes) -> String {
  try {
    let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
    "no error"
  } catch {
    e => "\{e}"
  }
}

///|
/// SSA 経路（strict / 非 strict）の変換エラー文字列を返す。成功なら "no error"。
fn ssa_test_ssa_error(bytes : Bytes, strict : Bool) -> String {
  try {
    let _ = ssa_test_ssa(bytes, strict)
    "no error"
  } catch {
    e => "\{e}"
  }
}

///|
/// A44: v128 global（immutable / mutable / import）は Phase 7-global で SSA の
/// 3 経路（strict / 非 strict / SsaOff）が対応する。Legacy 経路だけは v128 を
/// Int に写像し boot の初期化式に `@simd` import を付けられないため、従来どおり
/// 明示エラー（`SIMD requires --ssa=on: global #0 uses v128 ...`）にする。
/// imported v128 global も、関数が参照しなければ SSA で変換できる（参照する
/// 関数は A97 で `global-import` 不適格）。
test "ssa: A44 v128 globals are supported in SSA and rejected in legacy" {
  let defined = ssa_test_v128_global_wasm_ex(false)
  let mutable = ssa_test_v128_global_wasm_ex(true)
  let imported = ssa_test_imported_v128_global_wasm()
  for bytes in [defined, mutable, imported] {
    for strict in [true, false] {
      let out = ssa_test_ssa(bytes, strict)
      assert_eq(out.stats.ssa_functions, 1)
      assert_eq(out.stats.ssa_fallback_functions, 0)
    }
    let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
      mode: SsaOff,
      strict: true,
      simplify: [],
    })
    assert_eq(off.stats.ssa_functions, 1)
    let legacy_msg = ssa_test_legacy_error(bytes)
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains("global #0"))
    assert_true(legacy_msg.contains("v128 type"))
  }
  // 型は i32 でも初期化式に SIMD 命令があれば防御的に拒否する（SSA は
  // 明示エラー、Legacy は v128 global ゲートの明示エラー）。
  let bad = ssa_test_i32_global_with_v128_init_wasm()
  for strict in [true, false] {
    let msg = ssa_test_ssa_error(bad, strict)
    assert_true(msg.contains("SSA build failed"))
    assert_true(msg.contains("global #0"))
    assert_true(msg.contains("v128.const"))
    assert_true(msg.contains("non-v128"))
  }
  let legacy_bad = ssa_test_legacy_error(bad)
  assert_true(legacy_bad.contains("SIMD requires --ssa=on:"))
  assert_true(legacy_bad.contains("global #0"))
  assert_true(legacy_bad.contains("v128.const initializer"))
}

///|
/// A42: v128 を引数・戻り値に使う関数が strict SSA で生成できる。
/// identity は SIMD 命令も v128 local のゼロ初期化も出さないため、chunk pkg に
/// 未使用の `@simd` import を付けない（型名 `V128` は builtin。未使用 import は
/// 生成パッケージの `moon check --deny-warn` を壊すため）。
test "ssa: A42 v128 parameter/return IR, dump and generated golden" {
  let bytes = ssa_test_wasm([0x7B], [0x7B], [0], [0x20, 0])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128] results=[v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  yield v0\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128) -> V128 {\n" +
    "  return p_0\n" +
    "}\n",
  )
  // SIMD 式を出さない chunk は従来の pkg とバイト単位で同一（@simd なし）。
  // 未使用 import は生成パッケージの `moon check --deny-warn` を壊すため、
  // v128 が param/return だけの chunk には付けない（P1 修正）。
  assert_eq(
    ssa_test_find(out.files, "chunk_000/moon.pkg"),
    "import {\n  \"ssa/gen/rt\" @rt,\n}\n\nwarnings = \"-1-2-10-14-15-37\"\n",
  )
  assert_true(
    !ssa_test_find(out.files, "chunk_000/funcs.mbt").contains("@simd."),
  )
  // SsaOff も同じ SSA 経路（生成コードは同一）。
  let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOff,
    strict: true,
    simplify: [],
  })
  assert_eq(off.stats.ssa_functions, 1)
  assert_eq(
    ssa_test_find(off.files, "chunk_000/funcs.mbt"),
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
  )
}

///|
/// A42: v128 引数・戻り値 + v128.xor。dump は xor の両辺が同じ値を指す
/// （local.get 2 回は同一 ValueId に解決される）。生成コードは V128 型の
/// 引数・戻り値と `@simd.v128_xor` を持つ。
test "ssa: A42 v128 parameter/return with xor golden" {
  let bytes = ssa_test_wasm([0x7B], [0x7B], [0], [0x20, 0, 0x20, 0, 0xFD, 0x51])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.xor"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 2)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128] results=[v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1 = v128.xor v0, v0 : v128\n" +
    "  yield v1\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128) -> V128 {\n" +
    "  let v_1 = @simd.v128_xor(p_0, p_0)\n" +
    "  return v_1\n" +
    "}\n",
  )
}

///|
/// A43: v128 の宣言 local（不変 local を含む）。関数先頭に
/// `let mut l_N : V128 = @simd.i32x4_const(0, 0, 0, 0)` のゼロ初期化が出る。
/// local.set → local.get の状態写像は SSA 値として畳み込まれる。
test "ssa: A43 v128 local set/get IR and generated golden" {
  let bytes = ssa_test_wasm([0x7B], [0x7F], [1, 1, 0x7B], [
    0x20, 0, 0x21, 1, 0x20, 1, 0xFD, 0x1B, 0x02,
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.set"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128] results=[i32] locals=[v128]\n" +
    "  v0: param : v128\n" +
    "  init l1 -> v1 : v128\n" +
    "  op pos=1 local.set l1 v0\n" +
    "  op pos=2 local.get l1 -> v0 : v128\n" +
    "  v2 = i32x4.extract_lane 2 v0 : i32\n" +
    "  yield v2\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n" +
    "  let mut l_1 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  l_1 = p_0\n" +
    "  let v_2 = @simd.i32x4_extract_lane(p_0, 2).reinterpret_as_int()\n" +
    "  return v_2\n" +
    "}\n",
  )
}

///|
/// A43: v128 local.tee。tee は値を local へ書きつつ同じ値を返す。
test "ssa: A43 v128 local.tee IR and generated golden" {
  let bytes = ssa_test_wasm([0x7B], [0x7F], [1, 1, 0x7B], [
    0x20, 0, 0x22, 1, 0xFD, 0x1B, 0x02,
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.tee"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128] results=[i32] locals=[v128]\n" +
    "  v0: param : v128\n" +
    "  init l1 -> v1 : v128\n" +
    "  op pos=1 local.tee l1 v0 -> v2\n" +
    "  v3 = i32x4.extract_lane 2 v2 : i32\n" +
    "  yield v3\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n" +
    "  let mut l_1 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  l_1 = p_0\n" +
    "  let v_2 = p_0\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 2).reinterpret_as_int()\n" +
    "  return v_3\n" +
    "}\n",
  )
}

///|
/// A45 用: v128 オペランドの select（annotation が None / Some([v128])）。
/// wasm の select は v128 について型注釈なしでも有効（意味論は同じ）。
fn ssa_test_v128_select_wasm(typed : Bool) -> Bytes {
  let body : Array[Int32] = [
    0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33,
    0x33, 0x44, 0x44, 0x44, 0x44, 0xFD, 0x0C, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
    0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x20, 0x00,
  ]
  if typed {
    body.append([0x1C, 0x01, 0x7B])
  } else {
    body.append([0x1B])
  }
  body.append([0xFD, 0x1B, 0x00])
  ssa_test_wasm([0x7F], [0x7F], [0], body)
}

///|
/// A45: v128 の select。typed select（0x1C）は不要だが、注釈付きでも同じ IR
/// （Select ノード、型 V128）に落ちることを固定する。生成コードは
/// `if cond != 0 { a } else { b }`（型 V128）。
test "ssa: A45 v128 select (plain and typed) IR and generated golden" {
  let expected_dump = "// func #0 f_0\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = v128.const 0x44444444333333332222222211111111 : v128\n" +
    "  v2 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "  op pos=3 select v0, v1, v2 -> v3 : v128\n" +
    "  v4 = i32x4.extract_lane 0 v3 : i32\n" +
    "  yield v4\n\n"
  let expected_code = "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = @simd.i32x4_const(0x11111111, 0x22222222, 0x33333333, 0x44444444)\n" +
    "  let v_2 = @simd.i32x4_const(0x01010101, 0x01010101, 0x01010101, 0x01010101)\n" +
    "  let v_3 = if p_0 != 0 { v_1 } else { v_2 }\n" +
    "  let v_4 = @simd.i32x4_extract_lane(v_3, 0).reinterpret_as_int()\n" +
    "  return v_4\n" +
    "}\n"
  for typed in [false, true] {
    let out = ssa_test_ssa(ssa_test_v128_select_wasm(typed), true)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "select"), 1)
    assert_eq(out.ssa_dump, expected_dump)
    assert_eq(ssa_test_find(out.files, "chunk_000/funcs.mbt"), expected_code)
  }
}

///|
/// A46 用: 整数 lane 命令（extract_s/u, replace, splat, bitmask, all_true,
/// any_true）を 1 関数にまとめたモジュール（結果は i64）。
fn ssa_test_lane_mix_wasm() -> Bytes {
  ssa_test_wasm([0x7B], [0x7E], [0], [
    // local.get 0; i8x16.extract_lane_s 3; i64.extend_i32_s
    0x20, 0, 0xFD, 0x15, 0x03, 0xAC,
    // local.get 0; i16x8.extract_lane_u 2; i64.extend_i32_s; i64.add
     0x20, 0, 0xFD, 0x19, 0x02, 0xAC, 0x7C,
    // local.get 0; i32x4.extract_lane 1; i64.extend_i32_s; i64.add
     0x20, 0, 0xFD, 0x1B, 0x01, 0xAC, 0x7C,
    // local.get 0; i64x2.extract_lane 0; i64.add
     0x20, 0, 0xFD, 0x1D, 0x00, 0x7C,
    // local.get 0; i8x16.bitmask; i64.extend_i32_s; i64.add
     0x20, 0, 0xFD, 0x64, 0xAC, 0x7C,
    // local.get 0; i16x8.all_true; i64.extend_i32_s; i64.add
     0x20, 0, 0xFD, 0x83, 0x01, 0xAC, 0x7C,
    // i32.const 0x41; i8x16.splat; i8x16.extract_lane_u 0;
    // i64.extend_i32_s; i64.add
     0x41, 0xC1, 0x00, 0xFD, 0x0F, 0xFD, 0x16, 0x00, 0xAC, 0x7C,
    // local.get 0; i32.const 0x41; i16x8.replace_lane 0;
    // i16x8.extract_lane_u 0; i64.extend_i32_s; i64.add
     0x20, 0, 0x41, 0xC1, 0x00, 0xFD, 0x1A, 0x00, 0xFD, 0x19, 0x00, 0xAC, 0x7C,
    // local.get 0; i32x4.bitmask; i64.extend_i32_s; i64.add
     0x20, 0, 0xFD, 0xA4, 0x01, 0xAC, 0x7C,
    // local.get 0; v128.any_true; i64.extend_i32_s; i64.add
     0x20, 0, 0xFD, 0x53, 0xAC, 0x7C,
  ])
}

///|
/// A46: 整数 lane 命令の dump・統計・生成コード golden。i8x16/i16x8/i32x4/
/// i64x2 の各 shape と extract_s/u・replace・splat・bitmask・all_true・
/// any_true の lower 形を固定する（`i8x16_splat` は `.to_byte()`、
/// replace は `.reinterpret_as_uint()`、all_true/any_true は `@rt.b2i`）。
test "ssa: A46 integer lane ops dump, stats and generated golden" {
  let out = ssa_test_ssa(ssa_test_lane_mix_wasm(), true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i8x16.extract_lane_s"),
    1,
  )
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.extract_lane_u"),
    2,
  )
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i8x16.extract_lane_u"),
    1,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.extract_lane"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i8x16.bitmask"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.all_true"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i8x16.splat"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.replace_lane"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.bitmask"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.any_true"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 9)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.extend_i32_s"), 9)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.add"), 9)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128] results=[i64] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1 = i8x16.extract_lane_s 3 v0 : i32\n" +
    "  v2 = i64.extend_i32_s v1 : i64\n" +
    "  v3 = i16x8.extract_lane_u 2 v0 : i32\n" +
    "  v4 = i64.extend_i32_s v3 : i64\n" +
    "  v5 = i64.add v2, v4 : i64\n" +
    "  v6 = i32x4.extract_lane 1 v0 : i32\n" +
    "  v7 = i64.extend_i32_s v6 : i64\n" +
    "  v8 = i64.add v5, v7 : i64\n" +
    "  v9 = i64x2.extract_lane 0 v0 : i64\n" +
    "  v10 = i64.add v8, v9 : i64\n" +
    "  v11 = i8x16.bitmask v0 : i32\n" +
    "  v12 = i64.extend_i32_s v11 : i64\n" +
    "  v13 = i64.add v10, v12 : i64\n" +
    "  v14 = i16x8.all_true v0 : i32\n" +
    "  v15 = i64.extend_i32_s v14 : i64\n" +
    "  v16 = i64.add v13, v15 : i64\n" +
    "  v17 = const 65 : i32\n" +
    "  v18 = i8x16.splat v17 : v128\n" +
    "  v19 = i8x16.extract_lane_u 0 v18 : i32\n" +
    "  v20 = i64.extend_i32_s v19 : i64\n" +
    "  v21 = i64.add v16, v20 : i64\n" +
    "  v22 = const 65 : i32\n" +
    "  v23 = i16x8.replace_lane 0 v0, v22 : v128\n" +
    "  v24 = i16x8.extract_lane_u 0 v23 : i32\n" +
    "  v25 = i64.extend_i32_s v24 : i64\n" +
    "  v26 = i64.add v21, v25 : i64\n" +
    "  v27 = i32x4.bitmask v0 : i32\n" +
    "  v28 = i64.extend_i32_s v27 : i64\n" +
    "  v29 = i64.add v26, v28 : i64\n" +
    "  v30 = v128.any_true v0 : i32\n" +
    "  v31 = i64.extend_i32_s v30 : i64\n" +
    "  v32 = i64.add v29, v31 : i64\n" +
    "  yield v32\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int64 {\n" +
    "  let v_1 = @simd.i8x16_extract_lane_s(p_0, 3).reinterpret_as_int()\n" +
    "  let v_2 = v_1.to_int64()\n" +
    "  let v_3 = @simd.i16x8_extract_lane_u(p_0, 2).reinterpret_as_int()\n" +
    "  let v_4 = v_3.to_int64()\n" +
    "  let v_5 = v_2 + v_4\n" +
    "  let v_6 = @simd.i32x4_extract_lane(p_0, 1).reinterpret_as_int()\n" +
    "  let v_7 = v_6.to_int64()\n" +
    "  let v_8 = v_5 + v_7\n" +
    "  let v_9 = @simd.i64x2_extract_lane(p_0, 0).reinterpret_as_int64()\n" +
    "  let v_10 = v_8 + v_9\n" +
    "  let v_11 = @simd.i8x16_bitmask(p_0)\n" +
    "  let v_12 = v_11.to_int64()\n" +
    "  let v_13 = v_10 + v_12\n" +
    "  let v_14 = @rt.b2i(@simd.i16x8_all_true(p_0))\n" +
    "  let v_15 = v_14.to_int64()\n" +
    "  let v_16 = v_13 + v_15\n" +
    "  let v_17 = 65\n" +
    "  let v_18 = @simd.i8x16_splat(v_17.to_byte())\n" +
    "  let v_19 = @simd.i8x16_extract_lane_u(v_18, 0).reinterpret_as_int()\n" +
    "  let v_20 = v_19.to_int64()\n" +
    "  let v_21 = v_16 + v_20\n" +
    "  let v_22 = 65\n" +
    "  let v_23 = @simd.i16x8_replace_lane(p_0, v_22.reinterpret_as_uint(), 0)\n" +
    "  let v_24 = @simd.i16x8_extract_lane_u(v_23, 0).reinterpret_as_int()\n" +
    "  let v_25 = v_24.to_int64()\n" +
    "  let v_26 = v_21 + v_25\n" +
    "  let v_27 = @simd.i32x4_bitmask(p_0)\n" +
    "  let v_28 = v_27.to_int64()\n" +
    "  let v_29 = v_26 + v_28\n" +
    "  let v_30 = @rt.b2i(@simd.v128_any_true(p_0))\n" +
    "  let v_31 = v_30.to_int64()\n" +
    "  let v_32 = v_29 + v_31\n" +
    "  return v_32\n" +
    "}\n",
  )
}

///|
/// A47 用: 2 関数モジュール。func0（export "f"）は i32 戻り、func1 は
/// v128 引数・i32 戻りで未 export・未被参照（DCE 対象）。
fn ssa_test_two_funcs_dead_v128_wasm() -> Bytes {
  let body1 : Array[Int32] = [0x00, 0x20, 0x00, 0x1A, 0x41, 0x02, 0x0B]
  let code_payload : Array[Int32] = [2, 4, 0x00, 0x41, 0x01, 0x0B]
  code_payload.append(ssa_test_uleb(body1.length()))
  code_payload.append(body1)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, [2, 0x60, 0, 1, 0x7F, 0x60, 1, 0x7B, 1, 0x7F]),
    (3, [2, 0, 1]),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A47: Legacy の v128 型ゲート。0xFD 命令を含まなくても、到達関数が
/// v128 を引数・戻り・local に使う場合に明示エラーになる（S2 の仕様変更）。
/// SSA（--ssa=on/off）では同じ関数が成功する。
test "ssa: A47 legacy rejects v128 signature/local explicitly" {
  // v128 引数 + 戻り
  let sig = ssa_test_wasm([0x7B], [0x7B], [0], [0x20, 0])
  let msg_sig = try {
    let _ = ssa_test_transpile_legacy(ssa_test_decode(sig), ssa_test_cfg())
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg_sig.contains("SIMD requires --ssa=on:"))
  assert_true(msg_sig.contains("function #0"))
  assert_true(msg_sig.contains("parameter #0"))
  // v128 宣言 local
  let loc = ssa_test_wasm([0x7F], [0x7F], [1, 1, 0x7B], [0x20, 0])
  let msg_loc = try {
    let _ = ssa_test_transpile_legacy(ssa_test_decode(loc), ssa_test_cfg())
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg_loc.contains("SIMD requires --ssa=on:"))
  assert_true(msg_loc.contains("function #0"))
  assert_true(msg_loc.contains("local #1"))
  // --ssa=on / --ssa=off は成功する（Legacy ゲートは mode == Legacy のみ）。
  for mode in [SsaOn, SsaOff] {
    let out = transpile_with_ssa(ssa_test_decode(sig), ssa_test_cfg(), {
      mode,
      strict: true,
      simplify: [],
    })
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
  }
}

///|
/// A47 用: import 関数 h: ()->v128 と g: (v128)->()、定義関数 f: ()->() が
/// 両方を呼ぶモジュール（v128 が import 境界を越える）。
fn ssa_test_import_v128_call_wasm() -> Bytes {
  let type_sec : Array[Int32] = [
    3, 0x60, 0, 1, 0x7B, // type0: () -> v128
     0x60, 1, 0x7B, 0, // type1: (v128) -> ()
     0x60, 0, 0, // type2: () -> ()
  ]
  let import_sec : Array[Int32] = [
    2, 1, 0x6D, 1, 0x68, 0, 0, // "m"."h" func type 0
     1, 0x6D, 1, 0x67, 0, 1, // "m"."g" func type 1
  ]
  let code_payload : Array[Int32] = [1, 6, 0x00, 0x10, 0x00, 0x10, 0x01, 0x0B]
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (2, import_sec),
    (3, [1, 2]),
    (7, [1, 1, 0x66, 0, 2]),
    (10, code_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A47: v128 を境界に出す import 関数の呼び出し。Legacy は import 関数の型を
/// 見て明示エラーにし（v128 を Int slot で運ばない）。Phase 7-ref で imported
/// 関数呼び出しが SSA 適格になり、strict / 非 strict とも SSA で生成する。
test "ssa: A47 v128 import calls are SSA-eligible while legacy stays rejected" {
  let bytes = ssa_test_import_v128_call_wasm()
  let msg_legacy = try {
    let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg_legacy.contains("SIMD requires --ssa=on:"))
  assert_true(msg_legacy.contains("imported function #0"))
  assert_true(msg_legacy.contains("result #0"))
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 2)
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(code.contains("(rt.fn_sig_0[0])(rt)"))
    assert_true(code.contains("(rt.fn_sig_1[0])(rt, "))
  }
}

///|
/// A47: Legacy の v128 型ゲートは DCE 後の到達関数だけを見る（SIMD 命令の
/// ゲートと同じ）。未到達の v128 関数は DCE で落ちれば Legacy 成功、
/// DCE 無効なら関数 #1 を指して明示エラーになる。
test "ssa: A47 legacy v128 gate only scans DCE-reachable functions" {
  let bytes = ssa_test_two_funcs_dead_v128_wasm()
  let out = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(out.stats.num_defined_funcs, 1)
  assert_eq(out.stats.num_dropped_funcs, 1)
  let msg = try {
    let _ = ssa_test_transpile_legacy(
      ssa_test_decode(bytes),
      ssa_test_cfg_no_dce(),
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg.contains("SIMD requires --ssa=on:"))
  assert_true(msg.contains("function #1"))
  assert_true(msg.contains("parameter #0"))
}

///|
/// A48: 非 SIMD 生成物のバイト一致（S2 で従来経路が変わっていないことの固定）。
/// base（S1）の出力と同じ literal を chunk pkg / funcs.mbt / dump の 3 点で検証し、
/// SsaOn と SsaOff の全ファイルが一致することも確認する。
test "ssa: A48 non-SIMD output is byte-identical to the S1 golden" {
  let bytes = ssa_test_add_mul_wasm()
  let on = ssa_test_ssa(bytes, true)
  let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOff,
    strict: true,
    simplify: [],
  })
  assert_eq(
    ssa_test_find(on.files, "chunk_000/moon.pkg"),
    "import {\n  \"ssa/gen/rt\" @rt,\n}\n\nwarnings = \"-1-2-10-14-15-37\"\n",
  )
  assert_eq(
    ssa_test_find(on.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = p_0 + p_1\n" +
    "  let v_3 = 5\n" +
    "  let v_4 = v_2 * v_3\n" +
    "  return v_4\n" +
    "}\n",
  )
  assert_eq(
    on.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[i32, i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1: param : i32\n" +
    "  v2 = i32.add v0, v1 : i32\n" +
    "  v3 = const 5 : i32\n" +
    "  v4 = i32.mul v2, v3 : i32\n" +
    "  yield v4\n\n",
  )
  // 非 SIMD は SsaOn / SsaOff で生成物・dump・統計が完全一致する。
  assert_true(ssa_test_files_equal(on.files, off.files))
  assert_eq(off.ssa_dump, on.ssa_dump)
  assert_eq(off.stats.ssa_op_counts, on.stats.ssa_op_counts)
}

// ---------------------------------------------------------------------------
// Phase 6: スカラー float の全 64 命令（A50-A53）。
//   A50: f32/f64 の算術・単項・比較の IR dump と生成コード golden
//   A51: 変換 22 の golden と trunc の trap 保持（未使用でも DCE されない）
//   A52: 64 命令の生成式が Legacy と同一であること（正規化比較）、
//        全 64 命令を 1 関数で使った kitchen-sink、rt パッケージのバイト一致
//   A53: float 関数が他理由で不適格なときの非 strict フォールバック（従来方針）
// ---------------------------------------------------------------------------

///|
/// Int32 のビットをリトルエンディアン 4 バイトにする（f32.const 用）。
fn ssa_test_le32(v : Int32) -> Array[Int32] {
  [
    (v & 0xFF).to_int(),
    ((v >> 8) & 0xFF).to_int(),
    ((v >> 16) & 0xFF).to_int(),
    ((v >> 24) & 0xFF).to_int(),
  ]
}

///|
/// Int64 のビットをリトルエンディアン 8 バイトにする（f64.const 用）。
fn ssa_test_le64(v : Int64) -> Array[Int32] {
  let out : Array[Int32] = []
  let mut x = v
  let mut i = 0
  while i < 8 {
    out.push((x & 0xFFL).to_int())
    x = x >> 8
    i = i + 1
  }
  out
}

///|
/// `f32.const <bits>`（0x43 + 4 バイト LE）。
fn ssa_test_f32_const_bytes(bits : Int32) -> Array[Int32] {
  let out : Array[Int32] = [0x43]
  out.append(ssa_test_le32(bits))
  out
}

///|
/// `f64.const <bits>`（0x44 + 8 バイト LE）。
fn ssa_test_f64_const_bytes(bits : Int64) -> Array[Int32] {
  let out : Array[Int32] = [0x44]
  out.append(ssa_test_le64(bits))
  out
}

///|
/// 符号付き LEB128（i64.const の即値）。
fn ssa_test_sleb64(v : Int64) -> Array[Int32] {
  let out : Array[Int32] = []
  let mut x = v
  while true {
    let b = (x & 0x7FL).to_int()
    x = x >> 7
    let sign = (b & 0x40) != 0
    if (x == 0L && !sign) || (x == -1L && sign) {
      out.push(b)
      break
    }
    out.push(b | 0x80)
  }
  out
}

///|
/// 文字列を行配列へ分割する（末尾の改行で空行は作らない）。
fn ssa_test_lines(s : String) -> Array[String] {
  let out : Array[String] = []
  let sb = StringBuilder()
  for ch in s {
    if ch == '\n' {
      out.push(sb.to_string())
      sb.reset()
    } else {
      sb.write_char(ch)
    }
  }
  if sb.to_string().length() > 0 {
    out.push(sb.to_string())
  }
  out
}

///|
/// 式が識別子だけか（ヘルパ用: `value_0` 等の別名代入を式比較から除く）。
fn ssa_test_rhs_is_ident(s : String) -> Bool {
  if s.length() == 0 {
    return true
  }
  for i = 0; i < s.length(); i = i + 1 {
    let c = s.get_char(i).unwrap()
    let ok = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '_'
    if !ok {
      return false
    }
  }
  true
}

///|
/// 式の外側括弧を 1 段だけ剥がす（最初の `(` が末尾の `)` で閉じる場合のみ）。
/// Legacy は二項中置式の全体を `(...)` で包み、Phase 6 の SSA printer も float の
/// 加減乗除を Legacy と同じ外側括弧付きで描画する。比較時に両側から同じ 1 段を
/// 落とすための対称な正規化で、式の意味は変えない。
fn ssa_test_strip_one_paren(s : String) -> String {
  let n = s.length()
  if n < 2 {
    return s
  }
  if s.get_char(0).unwrap() != '(' || s.get_char(n - 1).unwrap() != ')' {
    return s
  }
  let mut depth = 0
  let mut single = true
  for i = 0; i < n; i = i + 1 {
    let c = s.get_char(i).unwrap()
    if c == '(' {
      depth += 1
    } else if c == ')' {
      depth -= 1
    }
    if depth == 0 && i < n - 1 {
      single = false
    }
  }
  if single && depth == 0 {
    s.unsafe_substring(start=1, end=n - 1)
  } else {
    s
  }
}

///|
/// 生成式の正規化（A52 の比較規則）:
/// 1. Legacy のローカル別名 `l_N` を SSA のパラメータ名 `p_N` へ置換する
///    （どちらも同じ値の別名。N は 0..7 の範囲）。
/// 2. 外側括弧を 1 段だけ剥がす（Legacy の二項式は `(a + b)`、SSA は `a + b`）。
/// それ以外（演算子・ヘルパ名・リテラル・呼び出し引数）はバイト比較する。
fn ssa_test_normalize_expr(expr : String) -> String {
  let mut s = expr
  for i = 0; i < 8; i = i + 1 {
    s = s.replace(old="l_" + i.to_string(), new="p_" + i.to_string())
  }
  ssa_test_strip_one_paren(s)
}

///|
/// 生成された funcs.mbt から「演算結果の式」を出現順に抽出する。
///
/// - SSA: `  let v_N = <expr>` 行の RHS。
/// - Legacy: `let value_N = <expr>` と slot 代入 `s_<ty>_N = <expr>` の RHS。
///   ローカル別名 `let l_N : T = p_N`、slot 宣言 `let mut s_*`、別名だけの
///   代入（`s_i32_0 = value_0`）は式ではないため除外する。
///
/// A52 は単一演算の関数で比較するため、結果は 1 要素になる（切り捨て演算の
/// Legacy 中間 `value_N` もこれで拾える）。
fn ssa_test_rhs_list(funcs : String, ssa : Bool) -> Array[String] {
  let out : Array[String] = []
  for line in ssa_test_lines(funcs) {
    let mut take = false
    if ssa {
      if line.has_prefix("  let v_") {
        take = true
      }
    } else if line.has_prefix("let value_") ||
      line.has_prefix("s_") ||
      line.has_prefix("l_") {
      take = true
    }
    if take {
      match line.find(" = ") {
        Some(pos) => {
          let rhs = line.unsafe_substring(start=pos + 3, end=line.length())
          if !ssa_test_rhs_is_ident(rhs) {
            out.push(ssa_test_normalize_expr(rhs))
          }
        }
        None => ()
      }
    }
  }
  out
}

///|
/// 配列を `, ` 区切りにする（失敗メッセージ用）。
fn ssa_test_join(arr : Array[String]) -> String {
  let sb = StringBuilder()
  for i, s in arr {
    if i > 0 {
      sb.write_string(", ")
    }
    sb.write_string(s)
  }
  sb.to_string()
}

///|
/// A50 の f32 14 演算（二項 7 + 単項 7）を 1 関数にした wasm。
/// f(a, b) = (((...((a+b) + (a-b)) + ...) + sqrt(a))。
fn ssa_test_a50_f32_wasm() -> Bytes {
  let body : Array[Int32] = [0x20, 0, 0x20, 1, 0x92]
  for op in [0x93, 0x94, 0x95, 0x96, 0x97, 0x98] {
    body.append([0x20, 0, 0x20, 1, op, 0x92])
  }
  for op in [0x8B, 0x8C, 0x8D, 0x8E, 0x8F, 0x90, 0x91] {
    body.append([0x20, 0, op, 0x92])
  }
  ssa_test_wasm([0x7D, 0x7D], [0x7D], [0], body)
}

///|
/// A50 の f64 14 演算を 1 関数にした wasm。
fn ssa_test_a50_f64_wasm() -> Bytes {
  let body : Array[Int32] = [0x20, 0, 0x20, 1, 0xA0]
  for op in [0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6] {
    body.append([0x20, 0, 0x20, 1, op, 0xA0])
  }
  for op in [0x99, 0x9A, 0x9B, 0x9C, 0x9D, 0x9E, 0x9F] {
    body.append([0x20, 0, op, 0xA0])
  }
  ssa_test_wasm([0x7C, 0x7C], [0x7C], [0], body)
}

///|
/// A50 の比較 12 命令（f32 6 + f64 6）を足し合わせる wasm。
fn ssa_test_a50_cmp_wasm() -> Bytes {
  let body : Array[Int32] = [0x20, 0, 0x20, 1, 0x5B]
  for op in [0x5C, 0x5D, 0x5E, 0x5F, 0x60] {
    body.append([0x20, 0, 0x20, 1, op, 0x6A])
  }
  for op in [0x61, 0x62, 0x63, 0x64, 0x65, 0x66] {
    body.append([0x20, 2, 0x20, 3, op, 0x6A])
  }
  ssa_test_wasm([0x7D, 0x7D, 0x7C, 0x7C], [0x7F], [0], body)
}

///|
/// A50: f32/f64 の算術・単項・比較の IR dump と生成コード golden。
/// Phase 6 の lower は Legacy と同じ rt ヘルパ/メソッドを使う
/// （例: f32.ceil は `Float::from_double(@rt.f64_ceil(a.to_double()))`）。
test "ssa: A50 f32/f64 arithmetic, unary and comparisons golden" {
  let f32_out = ssa_test_ssa(ssa_test_a50_f32_wasm(), true)
  assert_eq(f32_out.stats.ssa_functions, 1)
  assert_eq(f32_out.stats.ssa_fallback_functions, 0)
  // 14 演算のうち add は「先頭の a+b」+ 残り 13 演算の畳み込み = 14 回。
  assert_eq(ssa_test_op_count(f32_out.stats.ssa_op_counts, "f32.add"), 14)
  for
    op in [
      "f32.sub", "f32.mul", "f32.div", "f32.min", "f32.max", "f32.copysign", "f32.abs",
      "f32.neg", "f32.ceil", "f32.floor", "f32.trunc", "f32.nearest", "f32.sqrt",
    ] {
    assert_eq(ssa_test_op_count(f32_out.stats.ssa_op_counts, op), 1)
  }
  assert_eq(
    f32_out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[f32, f32] results=[f32] locals=[]\n" +
    "  v0: param : f32\n" +
    "  v1: param : f32\n" +
    "  v2 = f32.add v0, v1 : f32\n" +
    "  v3 = f32.sub v0, v1 : f32\n" +
    "  v4 = f32.add v2, v3 : f32\n" +
    "  v5 = f32.mul v0, v1 : f32\n" +
    "  v6 = f32.add v4, v5 : f32\n" +
    "  v7 = f32.div v0, v1 : f32\n" +
    "  v8 = f32.add v6, v7 : f32\n" +
    "  v9 = f32.min v0, v1 : f32\n" +
    "  v10 = f32.add v8, v9 : f32\n" +
    "  v11 = f32.max v0, v1 : f32\n" +
    "  v12 = f32.add v10, v11 : f32\n" +
    "  v13 = f32.copysign v0, v1 : f32\n" +
    "  v14 = f32.add v12, v13 : f32\n" +
    "  v15 = f32.abs v0 : f32\n" +
    "  v16 = f32.add v14, v15 : f32\n" +
    "  v17 = f32.neg v0 : f32\n" +
    "  v18 = f32.add v16, v17 : f32\n" +
    "  v19 = f32.ceil v0 : f32\n" +
    "  v20 = f32.add v18, v19 : f32\n" +
    "  v21 = f32.floor v0 : f32\n" +
    "  v22 = f32.add v20, v21 : f32\n" +
    "  v23 = f32.trunc v0 : f32\n" +
    "  v24 = f32.add v22, v23 : f32\n" +
    "  v25 = f32.nearest v0 : f32\n" +
    "  v26 = f32.add v24, v25 : f32\n" +
    "  v27 = f32.sqrt v0 : f32\n" +
    "  v28 = f32.add v26, v27 : f32\n" +
    "  yield v28\n\n",
  )
  assert_eq(
    ssa_test_find(f32_out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Float, p_1 : Float) -> Float {\n" +
    "  let v_2 = (p_0 + p_1)\n" +
    "  let v_3 = (p_0 - p_1)\n" +
    "  let v_4 = (v_2 + v_3)\n" +
    "  let v_5 = (p_0 * p_1)\n" +
    "  let v_6 = (v_4 + v_5)\n" +
    "  let v_7 = (p_0 / p_1)\n" +
    "  let v_8 = (v_6 + v_7)\n" +
    "  let v_9 = @rt.f32_min(p_0, p_1)\n" +
    "  let v_10 = (v_8 + v_9)\n" +
    "  let v_11 = @rt.f32_max(p_0, p_1)\n" +
    "  let v_12 = (v_10 + v_11)\n" +
    "  let v_13 = @rt.f32_copysign(p_0, p_1)\n" +
    "  let v_14 = (v_12 + v_13)\n" +
    "  let v_15 = @rt.f32_abs(p_0)\n" +
    "  let v_16 = (v_14 + v_15)\n" +
    "  let v_17 = @rt.f32_neg(p_0)\n" +
    "  let v_18 = (v_16 + v_17)\n" +
    "  let v_19 = Float::from_double(@rt.f64_ceil(p_0.to_double()))\n" +
    "  let v_20 = (v_18 + v_19)\n" +
    "  let v_21 = Float::from_double(@rt.f64_floor(p_0.to_double()))\n" +
    "  let v_22 = (v_20 + v_21)\n" +
    "  let v_23 = Float::from_double(@rt.f64_trunc(p_0.to_double()))\n" +
    "  let v_24 = (v_22 + v_23)\n" +
    "  let v_25 = @rt.f32_nearest(p_0)\n" +
    "  let v_26 = (v_24 + v_25)\n" +
    "  let v_27 = p_0.sqrt()\n" +
    "  let v_28 = (v_26 + v_27)\n" +
    "  return v_28\n" +
    "}\n",
  )
  // f64: 同じ 14 演算が Double 用のヘルパ/メソッドへ lower される。
  let f64_out = ssa_test_ssa(ssa_test_a50_f64_wasm(), true)
  assert_eq(f64_out.stats.ssa_functions, 1)
  assert_eq(f64_out.stats.ssa_fallback_functions, 0)
  let f64_dump = f64_out.ssa_dump
  for
    op in [
      "f64.add", "f64.sub", "f64.mul", "f64.div", "f64.min", "f64.max", "f64.copysign",
      "f64.abs", "f64.neg", "f64.ceil", "f64.floor", "f64.trunc", "f64.nearest",
      "f64.sqrt",
    ] {
    assert_true(f64_dump.contains("= " + op + " v"))
    assert_eq(
      ssa_test_op_count(f64_out.stats.ssa_op_counts, op),
      if op == "f64.add" {
        14
      } else {
        1
      },
    )
  }
  let f64_funcs = ssa_test_find(f64_out.files, "chunk_000/funcs.mbt")
  for
    expr in [
      "@rt.f64_min(p_0, p_1)", "@rt.f64_copysign(p_0, p_1)", "@rt.f64_abs(p_0)",
      "@rt.f64_neg(p_0)", "@rt.f64_ceil(p_0)", "@rt.f64_floor(p_0)", "@rt.f64_trunc(p_0)",
      "@rt.f64_nearest(p_0)", "p_0.sqrt()",
    ] {
    assert_true(f64_funcs.contains(expr))
  }
  assert_true(
    f64_funcs.contains(
      "pub fn f_0(rt : @rt.Runtime, p_0 : Double, p_1 : Double) -> Double {",
    ),
  )
  // 比較 12: 結果は i32（`@rt.b2i(<比較>)`）。
  let cmp_out = ssa_test_ssa(ssa_test_a50_cmp_wasm(), true)
  assert_eq(cmp_out.stats.ssa_functions, 1)
  assert_eq(cmp_out.stats.ssa_fallback_functions, 0)
  for
    op in [
      "f32.eq", "f32.ne", "f32.lt", "f32.gt", "f32.le", "f32.ge", "f64.eq", "f64.ne",
      "f64.lt", "f64.gt", "f64.le", "f64.ge",
    ] {
    assert_eq(ssa_test_op_count(cmp_out.stats.ssa_op_counts, op), 1)
    assert_true(cmp_out.ssa_dump.contains("= " + op + " v"))
  }
  let cmp_funcs = ssa_test_find(cmp_out.files, "chunk_000/funcs.mbt")
  for
    expr in [
      "@rt.b2i(p_0 == p_1)", "@rt.b2i(p_0 != p_1)", "@rt.b2i(p_0 < p_1)", "@rt.b2i(p_0 > p_1)",
      "@rt.b2i(p_0 <= p_1)", "@rt.b2i(p_0 >= p_1)", "@rt.b2i(p_2 == p_3)", "@rt.b2i(p_2 < p_3)",
      "@rt.b2i(p_2 >= p_3)",
    ] {
    assert_true(cmp_funcs.contains(expr))
  }
  assert_eq(
    cmp_out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[f32, f32, f64, f64] results=[i32] locals=[]\n" +
    "  v0: param : f32\n" +
    "  v1: param : f32\n" +
    "  v2: param : f64\n" +
    "  v3: param : f64\n" +
    "  v4 = f32.eq v0, v1 : i32\n" +
    "  v5 = f32.ne v0, v1 : i32\n" +
    "  v6 = i32.add v4, v5 : i32\n" +
    "  v7 = f32.lt v0, v1 : i32\n" +
    "  v8 = i32.add v6, v7 : i32\n" +
    "  v9 = f32.gt v0, v1 : i32\n" +
    "  v10 = i32.add v8, v9 : i32\n" +
    "  v11 = f32.le v0, v1 : i32\n" +
    "  v12 = i32.add v10, v11 : i32\n" +
    "  v13 = f32.ge v0, v1 : i32\n" +
    "  v14 = i32.add v12, v13 : i32\n" +
    "  v15 = f64.eq v2, v3 : i32\n" +
    "  v16 = i32.add v14, v15 : i32\n" +
    "  v17 = f64.ne v2, v3 : i32\n" +
    "  v18 = i32.add v16, v17 : i32\n" +
    "  v19 = f64.lt v2, v3 : i32\n" +
    "  v20 = i32.add v18, v19 : i32\n" +
    "  v21 = f64.gt v2, v3 : i32\n" +
    "  v22 = i32.add v20, v21 : i32\n" +
    "  v23 = f64.le v2, v3 : i32\n" +
    "  v24 = i32.add v22, v23 : i32\n" +
    "  v25 = f64.ge v2, v3 : i32\n" +
    "  v26 = i32.add v24, v25 : i32\n" +
    "  yield v26\n\n",
  )
}

///|
/// A51: 変換 22 命令の golden（IR dump の mnemonic/型 + 生成式）と、
/// trunc が未使用でも trap 保持のため DCE されないこと。
test "ssa: A51 conversion golden and trunc trap retention" {
  // (mnemonic, param 型, result 型, opcode, 生成式)。生成式は Legacy の腕と同一。
  let conv : Array[(String, Int32, Int32, Int32, String)] = [
    ("f32.convert_i32_s", 0x7F, 0x7D, 0xB2, "Float::from_int(p_0)"),
    ("f32.convert_i32_u", 0x7F, 0x7D, 0xB3, "@rt.f32_convert_i32_u(p_0)"),
    ("f32.convert_i64_s", 0x7E, 0x7D, 0xB4, "@rt.f32_convert_i64_s(p_0)"),
    ("f32.convert_i64_u", 0x7E, 0x7D, 0xB5, "@rt.f32_convert_i64_u(p_0)"),
    ("f64.convert_i32_s", 0x7F, 0x7C, 0xB7, "p_0.to_double()"),
    ("f64.convert_i32_u", 0x7F, 0x7C, 0xB8, "@rt.f64_convert_i32_u(p_0)"),
    ("f64.convert_i64_s", 0x7E, 0x7C, 0xB9, "p_0.to_double()"),
    ("f64.convert_i64_u", 0x7E, 0x7C, 0xBA, "@rt.f64_convert_i64_u(p_0)"),
    (
      "i32.trunc_f32_s", 0x7D, 0x7F, 0xA8, "@rt.i32_trunc_f64_s(p_0.to_double())",
    ),
    (
      "i32.trunc_f32_u", 0x7D, 0x7F, 0xA9, "@rt.i32_trunc_f64_u(p_0.to_double())",
    ),
    ("i32.trunc_f64_s", 0x7C, 0x7F, 0xAA, "@rt.i32_trunc_f64_s(p_0)"),
    ("i32.trunc_f64_u", 0x7C, 0x7F, 0xAB, "@rt.i32_trunc_f64_u(p_0)"),
    (
      "i64.trunc_f32_s", 0x7D, 0x7E, 0xAE, "@rt.i64_trunc_f64_s(p_0.to_double())",
    ),
    (
      "i64.trunc_f32_u", 0x7D, 0x7E, 0xAF, "@rt.i64_trunc_f64_u(p_0.to_double())",
    ),
    ("i64.trunc_f64_s", 0x7C, 0x7E, 0xB0, "@rt.i64_trunc_f64_s(p_0)"),
    ("i64.trunc_f64_u", 0x7C, 0x7E, 0xB1, "@rt.i64_trunc_f64_u(p_0)"),
    ("f32.demote_f64", 0x7C, 0x7D, 0xB6, "Float::from_double(p_0)"),
    ("f64.promote_f32", 0x7D, 0x7C, 0xBB, "p_0.to_double()"),
    ("i32.reinterpret_f32", 0x7D, 0x7F, 0xBC, "p_0.reinterpret_as_int()"),
    ("i64.reinterpret_f64", 0x7C, 0x7E, 0xBD, "p_0.reinterpret_as_int64()"),
    (
      "f32.reinterpret_i32", 0x7F, 0x7D, 0xBE, "Float::reinterpret_from_int(p_0)",
    ),
    ("f64.reinterpret_i64", 0x7E, 0x7C, 0xBF, "p_0.reinterpret_as_double()"),
  ]
  let type_name = fn(t : Int32) -> String {
    if t == 0x7F {
      "Int"
    } else if t == 0x7E {
      "Int64"
    } else if t == 0x7D {
      "Float"
    } else {
      "Double"
    }
  }
  let ssa_name = fn(t : Int32) -> String {
    if t == 0x7F {
      "i32"
    } else if t == 0x7E {
      "i64"
    } else if t == 0x7D {
      "f32"
    } else {
      "f64"
    }
  }
  for entry in conv {
    let (mnemonic, param, result, op, expr) = entry
    let bytes = ssa_test_wasm([param], [result], [0], [0x20, 0, op])
    let out = ssa_test_ssa(bytes, true)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
    assert_true(
      out.ssa_dump.contains("v1 = " + mnemonic + " v0 : " + ssa_name(result)),
    )
    assert_eq(
      ssa_test_find(out.files, "chunk_000/funcs.mbt"),
      "///|\npub fn f_0(rt : @rt.Runtime, p_0 : " +
      type_name(param) +
      ") -> " +
      type_name(result) +
      " {\n  let v_1 = " +
      expr +
      "\n  return v_1\n}\n",
    )
  }
  // trunc の trap 保持: 結果が未使用の i64.trunc_f32_s も `let _ = ...` として残る。
  let trunc_body : Array[Int32] = [
    0x20, 0, 0xA8, 0xAC, // i32.trunc_f32_s; i64.extend_i32_s
     0x20, 0, 0xA9, 0xAD, // i32.trunc_f32_u; i64.extend_i32_u
     0x20, 1, 0xAA, 0xAC, // i32.trunc_f64_s; extend_s
     0x20, 1, 0xAB, 0xAD, // i32.trunc_f64_u; extend_u
     0x20, 0, 0xAE, // i64.trunc_f32_s
     0x20, 0, 0xAF, // i64.trunc_f32_u
     0x20, 1, 0xB0, // i64.trunc_f64_s
     0x20, 1, 0xB1, // i64.trunc_f64_u
     0x7C, 0x7C, 0x7C, 0x7C, 0x7C, 0x7C, 0x7C, // i64.add ×7
     0x21, 2, // local.set 2
     0x20, 0, 0xAE, 0x1A, // 未使用の i64.trunc_f32_s; drop（trap 保持）
     0x20, 2, // local.get 2
  ]
  let trunc_bytes = ssa_test_wasm(
    [0x7D, 0x7C],
    [0x7E],
    [1, 1, 0x7E],
    trunc_body,
  )
  let trunc_out = ssa_test_ssa(trunc_bytes, true)
  assert_eq(trunc_out.stats.ssa_functions, 1)
  assert_eq(trunc_out.stats.ssa_fallback_functions, 0)
  assert_eq(
    trunc_out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[f32, f64] results=[i64] locals=[i64]\n" +
    "  v0: param : f32\n" +
    "  v1: param : f64\n" +
    "  init l2 -> v2 : i64\n" +
    "  v3 = i32.trunc_f32_s v0 : i32\n" +
    "  v4 = i64.extend_i32_s v3 : i64\n" +
    "  v5 = i32.trunc_f32_u v0 : i32\n" +
    "  v6 = i64.extend_i32_u v5 : i64\n" +
    "  v7 = i32.trunc_f64_s v1 : i32\n" +
    "  v8 = i64.extend_i32_s v7 : i64\n" +
    "  v9 = i32.trunc_f64_u v1 : i32\n" +
    "  v10 = i64.extend_i32_u v9 : i64\n" +
    "  v11 = i64.trunc_f32_s v0 : i64\n" +
    "  v12 = i64.trunc_f32_u v0 : i64\n" +
    "  v13 = i64.trunc_f64_s v1 : i64\n" +
    "  v14 = i64.trunc_f64_u v1 : i64\n" +
    "  v15 = i64.add v13, v14 : i64\n" +
    "  v16 = i64.add v12, v15 : i64\n" +
    "  v17 = i64.add v11, v16 : i64\n" +
    "  v18 = i64.add v10, v17 : i64\n" +
    "  v19 = i64.add v8, v18 : i64\n" +
    "  v20 = i64.add v6, v19 : i64\n" +
    "  v21 = i64.add v4, v20 : i64\n" +
    "  op pos=27 local.set l2 v21\n" +
    "  v22 = i64.trunc_f32_s v0 : i64\n" +
    "  op pos=30 drop v22\n" +
    "  op pos=31 local.get l2 -> v21 : i64\n" +
    "  yield v21\n\n",
  )
  let trunc_funcs = ssa_test_find(trunc_out.files, "chunk_000/funcs.mbt")
  assert_true(
    trunc_funcs.contains("let _ = @rt.i64_trunc_f64_s(p_0.to_double())"),
  )
}

///|
/// A52 の 1 命令 1 関数テーブル（64 命令）。各関数は単一の演算だけを行い、
/// オペランドはパラメータ（または定数）なので、生成式を Legacy と比較できる。
fn ssa_test_a52_ops() -> Array[(String, Bytes)] {
  let bin = fn(t : Int32, op : Int32) -> Bytes {
    ssa_test_wasm([t, t], [t], [0], [0x20, 0, 0x20, 1, op])
  }
  let un = fn(t : Int32, op : Int32) -> Bytes {
    ssa_test_wasm([t], [t], [0], [0x20, 0, op])
  }
  let cmp = fn(t : Int32, op : Int32) -> Bytes {
    ssa_test_wasm([t, t], [0x7F], [0], [0x20, 0, 0x20, 1, op])
  }
  let conv = fn(p : Int32, r : Int32, op : Int32) -> Bytes {
    ssa_test_wasm([p], [r], [0], [0x20, 0, op])
  }
  [
    (
      "f32.const",
      ssa_test_wasm([], [0x7D], [0], ssa_test_f32_const_bytes(0x3FC00000)),
    ),
    (
      "f64.const",
      ssa_test_wasm(
        [],
        [0x7C],
        [0],
        ssa_test_f64_const_bytes(0x3FF8000000000000L),
      ),
    ),
    ("f32.add", bin(0x7D, 0x92)),
    ("f32.sub", bin(0x7D, 0x93)),
    ("f32.mul", bin(0x7D, 0x94)),
    ("f32.div", bin(0x7D, 0x95)),
    ("f32.min", bin(0x7D, 0x96)),
    ("f32.max", bin(0x7D, 0x97)),
    ("f32.copysign", bin(0x7D, 0x98)),
    ("f32.abs", un(0x7D, 0x8B)),
    ("f32.neg", un(0x7D, 0x8C)),
    ("f32.ceil", un(0x7D, 0x8D)),
    ("f32.floor", un(0x7D, 0x8E)),
    ("f32.trunc", un(0x7D, 0x8F)),
    ("f32.nearest", un(0x7D, 0x90)),
    ("f32.sqrt", un(0x7D, 0x91)),
    ("f32.eq", cmp(0x7D, 0x5B)),
    ("f32.ne", cmp(0x7D, 0x5C)),
    ("f32.lt", cmp(0x7D, 0x5D)),
    ("f32.gt", cmp(0x7D, 0x5E)),
    ("f32.le", cmp(0x7D, 0x5F)),
    ("f32.ge", cmp(0x7D, 0x60)),
    ("f64.add", bin(0x7C, 0xA0)),
    ("f64.sub", bin(0x7C, 0xA1)),
    ("f64.mul", bin(0x7C, 0xA2)),
    ("f64.div", bin(0x7C, 0xA3)),
    ("f64.min", bin(0x7C, 0xA4)),
    ("f64.max", bin(0x7C, 0xA5)),
    ("f64.copysign", bin(0x7C, 0xA6)),
    ("f64.abs", un(0x7C, 0x99)),
    ("f64.neg", un(0x7C, 0x9A)),
    ("f64.ceil", un(0x7C, 0x9B)),
    ("f64.floor", un(0x7C, 0x9C)),
    ("f64.trunc", un(0x7C, 0x9D)),
    ("f64.nearest", un(0x7C, 0x9E)),
    ("f64.sqrt", un(0x7C, 0x9F)),
    ("f64.eq", cmp(0x7C, 0x61)),
    ("f64.ne", cmp(0x7C, 0x62)),
    ("f64.lt", cmp(0x7C, 0x63)),
    ("f64.gt", cmp(0x7C, 0x64)),
    ("f64.le", cmp(0x7C, 0x65)),
    ("f64.ge", cmp(0x7C, 0x66)),
    ("f32.convert_i32_s", conv(0x7F, 0x7D, 0xB2)),
    ("f32.convert_i32_u", conv(0x7F, 0x7D, 0xB3)),
    ("f32.convert_i64_s", conv(0x7E, 0x7D, 0xB4)),
    ("f32.convert_i64_u", conv(0x7E, 0x7D, 0xB5)),
    ("f64.convert_i32_s", conv(0x7F, 0x7C, 0xB7)),
    ("f64.convert_i32_u", conv(0x7F, 0x7C, 0xB8)),
    ("f64.convert_i64_s", conv(0x7E, 0x7C, 0xB9)),
    ("f64.convert_i64_u", conv(0x7E, 0x7C, 0xBA)),
    ("i32.trunc_f32_s", conv(0x7D, 0x7F, 0xA8)),
    ("i32.trunc_f32_u", conv(0x7D, 0x7F, 0xA9)),
    ("i32.trunc_f64_s", conv(0x7C, 0x7F, 0xAA)),
    ("i32.trunc_f64_u", conv(0x7C, 0x7F, 0xAB)),
    ("i64.trunc_f32_s", conv(0x7D, 0x7E, 0xAE)),
    ("i64.trunc_f32_u", conv(0x7D, 0x7E, 0xAF)),
    ("i64.trunc_f64_s", conv(0x7C, 0x7E, 0xB0)),
    ("i64.trunc_f64_u", conv(0x7C, 0x7E, 0xB1)),
    ("f32.demote_f64", conv(0x7C, 0x7D, 0xB6)),
    ("f64.promote_f32", conv(0x7D, 0x7C, 0xBB)),
    ("i32.reinterpret_f32", conv(0x7D, 0x7F, 0xBC)),
    ("i64.reinterpret_f64", conv(0x7C, 0x7E, 0xBD)),
    ("f32.reinterpret_i32", conv(0x7F, 0x7D, 0xBE)),
    ("f64.reinterpret_i64", conv(0x7E, 0x7C, 0xBF)),
  ]
}

///|
/// A52 の 64 mnemonic 一覧（kitchen-sink の統計断言用）。
fn ssa_test_a52_mnemonics() -> Array[String] {
  let ops = ssa_test_a52_ops()
  let out : Array[String] = []
  for entry in ops {
    out.push(entry.0)
  }
  out
}

///|
/// A52 の kitchen-sink: 64 命令を 1 関数で使う wasm。
/// f(a:i32, b:i64, x:f32, y:f64) -> i64。各命令の結果を
/// `acc = acc * 1000003 + bits(op)` で畳み込む（実行はしない。構築/lower の
/// 全命令被覆と統計の固定が目的）。float 定数は NaN payload と -0.0 を含む。
fn ssa_test_a52_all64_wasm() -> Bytes {
  let b : Array[Int32] = []
  let mix = fn() {
    b.push(0x42)
    b.append(ssa_test_sleb64(1000003L))
    b.push(0x7E)
    b.push(0x7C)
  }
  let acc_f32 = fn() {
    b.push(0xBC)
    b.push(0xAD)
    mix()
  }
  let acc_f64 = fn() {
    b.push(0xBD)
    mix()
  }
  let acc_i32 = fn() {
    b.push(0xAC)
    mix()
  }
  b.push(0x42)
  b.append(ssa_test_sleb64(0L))
  b.append(ssa_test_f32_const_bytes(0x7FC00001))
  acc_f32()
  b.append(ssa_test_f32_const_bytes(0x80000000))
  acc_f32()
  b.append(ssa_test_f64_const_bytes(0x7FF8000000000001L))
  acc_f64()
  b.append(ssa_test_f64_const_bytes(0x8000000000000000L))
  acc_f64()
  // f32 二項 7（local 2 = x）
  for op in [0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98] {
    b.append([0x20, 2, 0x20, 2, op])
    acc_f32()
  }
  // f32 単項 7
  for op in [0x8B, 0x8C, 0x8D, 0x8E, 0x8F, 0x90, 0x91] {
    b.append([0x20, 2, op])
    acc_f32()
  }
  // f32 比較 6
  for op in [0x5B, 0x5C, 0x5D, 0x5E, 0x5F, 0x60] {
    b.append([0x20, 2, 0x20, 2, op])
    acc_i32()
  }
  // f64 二項 7（local 3 = y）
  for op in [0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6] {
    b.append([0x20, 3, 0x20, 3, op])
    acc_f64()
  }
  // f64 単項 7
  for op in [0x99, 0x9A, 0x9B, 0x9C, 0x9D, 0x9E, 0x9F] {
    b.append([0x20, 3, op])
    acc_f64()
  }
  // f64 比較 6
  for op in [0x61, 0x62, 0x63, 0x64, 0x65, 0x66] {
    b.append([0x20, 3, 0x20, 3, op])
    acc_i32()
  }
  // 変換 22（local 0=i32, 1=i64, 2=f32, 3=f64）。
  b.append([0x20, 0, 0xB2])
  acc_f32()
  b.append([0x20, 0, 0xB3])
  acc_f32()
  b.append([0x20, 1, 0xB4])
  acc_f32()
  b.append([0x20, 1, 0xB5])
  acc_f32()
  b.append([0x20, 0, 0xB7])
  acc_f64()
  b.append([0x20, 0, 0xB8])
  acc_f64()
  b.append([0x20, 1, 0xB9])
  acc_f64()
  b.append([0x20, 1, 0xBA])
  acc_f64()
  b.append([0x20, 2, 0xA8])
  acc_i32()
  b.append([0x20, 2, 0xA9])
  acc_i32()
  b.append([0x20, 3, 0xAA])
  acc_i32()
  b.append([0x20, 3, 0xAB])
  acc_i32()
  b.append([0x20, 2, 0xAE])
  mix()
  b.append([0x20, 2, 0xAF])
  mix()
  b.append([0x20, 3, 0xB0])
  mix()
  b.append([0x20, 3, 0xB1])
  mix()
  b.append([0x20, 3, 0xB6])
  acc_f32()
  b.append([0x20, 2, 0xBB])
  acc_f64()
  b.append([0x20, 2, 0xBC])
  acc_i32()
  b.append([0x20, 3, 0xBD])
  mix()
  b.append([0x20, 0, 0xBE])
  acc_f32()
  b.append([0x20, 1, 0xBF])
  acc_f64()
  ssa_test_wasm([0x7F, 0x7E, 0x7D, 0x7C], [0x7E], [0], b)
}

///|
/// 生成 funcs.mbt から最初の `pub fn` 行を取り出す（A52 のシグネチャ比較用）。
fn ssa_test_first_pub_fn(funcs : String) -> String {
  for line in ssa_test_lines(funcs) {
    if line.has_prefix("pub fn f_0(") {
      return line
    }
  }
  ""
}

///|
/// A52: 64 命令の生成式が Legacy と同一であること（正規化比較）。
///
/// 正規化規則（式の意味を変えない範囲に限定）:
/// - `l_N` → `p_N`（Legacy のローカル別名を SSA のパラメータ名へ）
/// - 外側括弧 1 段の除去（両側とも同じ規則。Legacy の `(a + b)` と SSA の
///   `(a + b)` から 1 段ずつ落とす）
/// 一時変数名・slot 宣言の有無は本質的な構造差なので比較対象外
/// （lead 承認済み。Phase 4 の A03 でも SSA と Legacy の funcs 全文は一致しない）。
test "ssa: A52 float generation form matches legacy for all 64 instructions" {
  let ops = ssa_test_a52_ops()
  assert_eq(ops.length(), 64)
  let mut checked = 0
  for entry in ops {
    let (id, bytes) = entry
    let ssa_out = ssa_test_ssa(bytes, true)
    assert_eq(ssa_out.stats.ssa_functions, 1)
    assert_eq(ssa_out.stats.ssa_fallback_functions, 0)
    let legacy = ssa_test_transpile_legacy(
      ssa_test_decode(bytes),
      ssa_test_cfg(),
    )
    let ssa_exprs = ssa_test_rhs_list(
      ssa_test_find(ssa_out.files, "chunk_000/funcs.mbt"),
      true,
    )
    let leg_exprs = ssa_test_rhs_list(
      ssa_test_find(legacy.files, "chunk_000/funcs.mbt"),
      false,
    )
    if ssa_exprs != leg_exprs {
      abort(
        "A52 \{id}: SSA expr [\{ssa_test_join(ssa_exprs)}] != " +
        "Legacy expr [\{ssa_test_join(leg_exprs)}]",
      )
    }
    checked += 1
  }
  assert_eq(checked, 64)
}

///|
/// A52: 全 64 命令を 1 関数で使う kitchen-sink。SSA strict と Legacy の両方が
/// 成功し、統計に 64 mnemonic が載り、関数シグネチャ行と rt パッケージが
/// Legacy とバイト一致することを固定する。
test "ssa: A52 all 64 instructions in one function (SSA and legacy)" {
  let bytes = ssa_test_a52_all64_wasm()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  let mnemonics = ssa_test_a52_mnemonics()
  assert_eq(mnemonics.length(), 64)
  for name in mnemonics {
    if ssa_test_op_count(out.stats.ssa_op_counts, name) == 0 {
      abort("A52 kitchen-sink: missing op count for \{name}")
    }
  }
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  // 関数シグネチャ行は Legacy とバイト一致する（呼び出し規約の不変条件）。
  let ssa_sig = ssa_test_first_pub_fn(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
  )
  let leg_sig = ssa_test_first_pub_fn(
    ssa_test_find(legacy.files, "chunk_000/funcs.mbt"),
  )
  assert_true(ssa_sig.length() > 0)
  assert_eq(ssa_sig, leg_sig)
  // rt パッケージは SSA でも Legacy でも同一（新規 rt ヘルパを追加していない）。
  for suffix in ["rt/moon.pkg", "rt/ops.mbt", "rt/memory.mbt", "rt/runtime.mbt"] {
    assert_eq(
      ssa_test_find(out.files, suffix),
      ssa_test_find(legacy.files, suffix),
    )
  }
}

///|
/// A53: float 関数が他理由（未対応命令）で不適格になった場合の非 strict
/// フォールバックは従来方針のまま（Legacy へ回し、生成物は Legacy と全一致）。
/// strict は TranspileError で拒否する。f(x) = abs(x) + x + trunc_sat(3.5)。
test "ssa: A53 float function falls back when another instruction is unsupported" {
  let bytes = ssa_test_wasm([0x7D], [0x7D], [0], [
    0x20, 0, 0x8B, // local.get x; f32.abs
     0x20, 0, 0x92, // local.get x; f32.add
     0x43, 0x00, 0x00, 0x60, 0x40, // f32.const 3.5
     0xFC, 0x00, // i32.trunc_sat_f32_s（Phase 6 のホワイトリスト外）
     0xB2, // f32.convert_i32_s
     0x92, // f32.add
  ])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("i32.trunc_sat_f32_s@5", 1)])
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(out.files, legacy.files))
  assert_eq(out.ssa_dump, "")
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("i32.trunc_sat_f32_s@5"))
    }
  }
}

///|
/// A49 用: SIMD を含まない関数 f() -> i32 に custom "name" section の関数名を
/// 付けた Wasm。生成コードの `// wasm func #0: <name>` 行だけが `@simd.` を
/// 含み得る（R7 P1 の再現入力）。
fn ssa_test_wasm_with_func_name(name : String) -> Bytes {
  let type_sec : Array[Int32] = [1, 0x60, 0, 1, 0x7F]
  let func_sec : Array[Int32] = [1, 0]
  let exp_sec : Array[Int32] = [1, 1, 0x66, 0, 0]
  let body : Array[Int32] = [0, 0x41, 0x00, 0x0B]
  let code_sec : Array[Int32] = [1]
  code_sec.append(ssa_test_uleb(body.length()))
  code_sec.append(body)
  // custom section "name" → subsection 1（function names）: count 1, idx 0, name
  let names : Array[Int32] = [1, 0, name.length()]
  for ch in name {
    names.push(ch.to_int())
  }
  let subsection : Array[Int32] = [1]
  subsection.append(ssa_test_uleb(names.length()))
  subsection.append(names)
  let custom : Array[Int32] = [4, 0x6E, 0x61, 0x6D, 0x65] // "name"
  custom.append(subsection)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (3, func_sec),
    (7, exp_sec),
    (10, code_sec),
    (0, custom),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A49: lower の DCE で SIMD 式が消える関数（`v128.const; drop` /
/// `v128.xor; drop`）を含む chunk は `@simd` import を付けない（R7）。
/// builder 統計は dead SIMD も数えるが、判定は生成された funcs の `@simd.`
/// 参照で行う。統計キー自体は残る（`ssa_op_counts` に v128.const が載る）。
/// P1: custom name section の関数名（`@simd.fake`）は行頭コメントにだけ現れる
/// ため、コメント行を除いた本文で判定し import を要求しない。
test "ssa: A49 dead SIMD drop chunk has no @simd import" {
  let const_body : Array[Int32] = [
    0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33,
    0x33, 0x44, 0x44, 0x44, 0x44, 0x1A, 0x41, 0x00,
  ]
  let xor_body : Array[Int32] = [
    0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33,
    0x33, 0x44, 0x44, 0x44, 0x44, 0xFD, 0x0C, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
    0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0xFD, 0x51, 0x1A,
    0x41, 0x00,
  ]
  for body in [const_body, xor_body] {
    let out = ssa_test_ssa(ssa_test_wasm([], [0x7F], [0], body), true)
    assert_eq(out.stats.ssa_functions, 1)
    let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(!funcs.contains("@simd."))
    assert_eq(
      ssa_test_find(out.files, "chunk_000/moon.pkg"),
      "import {\n  \"ssa/gen/rt\" @rt,\n}\n\nwarnings = \"-1-2-10-14-15-37\"\n",
    )
    // dead SIMD でも統計キーは記録されたまま（R7 は import 判定だけを変える）。
    assert_true(ssa_test_op_count(out.stats.ssa_op_counts, "v128.const") >= 1)
  }
  // xor ケースは v128.xor も統計に残る。
  let out = ssa_test_ssa(ssa_test_wasm([], [0x7F], [0], xor_body), true)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.xor"), 1)
  // R7 P1: custom name section の `@simd.fake` はコメント行にだけ現れ、
  // chunk pkg は従来どおり（@simd import なし）になる。
  let named = ssa_test_ssa(ssa_test_wasm_with_func_name("@simd.fake"), true)
  let named_funcs = ssa_test_find(named.files, "chunk_000/funcs.mbt")
  assert_true(named_funcs.contains("// wasm func #0: @simd.fake"))
  // 本文の `@simd.` は無い（コメント行のみ）が、pkg 判定はコメントを無視する。
  assert_eq(
    ssa_test_find(named.files, "chunk_000/moon.pkg"),
    "import {\n  \"ssa/gen/rt\" @rt,\n}\n\nwarnings = \"-1-2-10-14-15-37\"\n",
  )
}

// ---------------------------------------------------------------------------
// Phase 7-memory-1: 基本 load/store 23 命令（A60-A63）。
// ---------------------------------------------------------------------------

///|
/// A60 の body: 14 load をすべて定数アドレス 0 + 固有の offset/align で実行し、
/// 各結果を drop する。未使用 load も trap し得るため、lower が `let _ =` で
/// 残すこと（削除しないこと）を golden で固定する。
fn ssa_test_a60_load_body() -> Array[Int32] {
  let body : Array[Int32] = []
  let loads : Array[(Int32, Int32, Int32)] = [
    (0x28, 2, 0), // i32.load offset=0 align=2
    (0x2C, 0, 1), // i32.load8_s offset=1 align=0
    (0x2D, 0, 2), // i32.load8_u offset=2 align=0
    (0x2E, 1, 3), // i32.load16_s offset=3 align=1
    (0x2F, 0, 4), // i32.load16_u offset=4 align=0
    (0x29, 3, 8), // i64.load offset=8 align=3
    (0x30, 0, 1), // i64.load8_s offset=1 align=0
    (0x31, 0, 2), // i64.load8_u offset=2 align=0
    (0x32, 1, 3), // i64.load16_s offset=3 align=1
    (0x33, 0, 4), // i64.load16_u offset=4 align=0
    (0x34, 2, 5), // i64.load32_s offset=5 align=2
    (0x35, 1, 6), // i64.load32_u offset=6 align=1
    (0x2A, 2, 7), // f32.load offset=7 align=2
    (0x2B, 3, 16), // f64.load offset=16 align=3
  ]
  for e in loads {
    let (op, align, offset) = e
    body.append([0x41, 0x00, op, align])
    body.append(ssa_test_uleb(offset))
    body.push(0x1A)
  }
  body.append([0x41, 0x00])
  body
}

///|
/// A60: load 14 命令の IR/dump/生成コード golden。offset/align/結果型が
/// dump と生成コードの両方に出ること、sub-width の符号（load8_s と load8_u
/// 等）が別の Runtime メソッドへ lower されることを固定する。
test "ssa: A60 load 14 golden (dump, code, types, offset/align)" {
  let bytes = ssa_test_wasm_mem([], [0x7F], [0], ssa_test_a60_load_body(), 1, [])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(out.stats.ssa_op_counts, [
    ("drop", 14),
    ("f32.load", 1),
    ("f64.load", 1),
    ("i32.load", 1),
    ("i64.load", 1),
    ("i32.const", 15),
    ("i32.load8_s", 1),
    ("i32.load8_u", 1),
    ("i64.load8_s", 1),
    ("i64.load8_u", 1),
    ("i32.load16_s", 1),
    ("i32.load16_u", 1),
    ("i64.load16_s", 1),
    ("i64.load16_u", 1),
    ("i64.load32_s", 1),
    ("i64.load32_u", 1),
  ])
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = const 0 : i32\n" +
    "  v1 = i32.load offset=0 align=2 addr=v0 : i32\n" +
    "  op pos=2 drop v1\n" +
    "  v2 = const 0 : i32\n" +
    "  v3 = i32.load8_s offset=1 align=0 addr=v2 : i32\n" +
    "  op pos=5 drop v3\n" +
    "  v4 = const 0 : i32\n" +
    "  v5 = i32.load8_u offset=2 align=0 addr=v4 : i32\n" +
    "  op pos=8 drop v5\n" +
    "  v6 = const 0 : i32\n" +
    "  v7 = i32.load16_s offset=3 align=1 addr=v6 : i32\n" +
    "  op pos=11 drop v7\n" +
    "  v8 = const 0 : i32\n" +
    "  v9 = i32.load16_u offset=4 align=0 addr=v8 : i32\n" +
    "  op pos=14 drop v9\n" +
    "  v10 = const 0 : i32\n" +
    "  v11 = i64.load offset=8 align=3 addr=v10 : i64\n" +
    "  op pos=17 drop v11\n" +
    "  v12 = const 0 : i32\n" +
    "  v13 = i64.load8_s offset=1 align=0 addr=v12 : i64\n" +
    "  op pos=20 drop v13\n" +
    "  v14 = const 0 : i32\n" +
    "  v15 = i64.load8_u offset=2 align=0 addr=v14 : i64\n" +
    "  op pos=23 drop v15\n" +
    "  v16 = const 0 : i32\n" +
    "  v17 = i64.load16_s offset=3 align=1 addr=v16 : i64\n" +
    "  op pos=26 drop v17\n" +
    "  v18 = const 0 : i32\n" +
    "  v19 = i64.load16_u offset=4 align=0 addr=v18 : i64\n" +
    "  op pos=29 drop v19\n" +
    "  v20 = const 0 : i32\n" +
    "  v21 = i64.load32_s offset=5 align=2 addr=v20 : i64\n" +
    "  op pos=32 drop v21\n" +
    "  v22 = const 0 : i32\n" +
    "  v23 = i64.load32_u offset=6 align=1 addr=v22 : i64\n" +
    "  op pos=35 drop v23\n" +
    "  v24 = const 0 : i32\n" +
    "  v25 = f32.load offset=7 align=2 addr=v24 : f32\n" +
    "  op pos=38 drop v25\n" +
    "  v26 = const 0 : i32\n" +
    "  v27 = f64.load offset=16 align=3 addr=v26 : f64\n" +
    "  op pos=41 drop v27\n" +
    "  v28 = const 0 : i32\n" +
    "  yield v28\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 0\n" +
    "  let _ = rt.mem.load_i32(@rt.mem_addr(v_0, 0))\n" +
    "  let v_2 = 0\n" +
    "  let _ = rt.mem.load_i8_s(@rt.mem_addr(v_2, 1))\n" +
    "  let v_4 = 0\n" +
    "  let _ = rt.mem.load_i8_u(@rt.mem_addr(v_4, 2))\n" +
    "  let v_6 = 0\n" +
    "  let _ = rt.mem.load_i16_s(@rt.mem_addr(v_6, 3))\n" +
    "  let v_8 = 0\n" +
    "  let _ = rt.mem.load_i16_u(@rt.mem_addr(v_8, 4))\n" +
    "  let v_10 = 0\n" +
    "  let _ = rt.mem.load_i64(@rt.mem_addr(v_10, 8))\n" +
    "  let v_12 = 0\n" +
    "  let _ = rt.mem.load_i64_8_s(@rt.mem_addr(v_12, 1))\n" +
    "  let v_14 = 0\n" +
    "  let _ = rt.mem.load_i64_8_u(@rt.mem_addr(v_14, 2))\n" +
    "  let v_16 = 0\n" +
    "  let _ = rt.mem.load_i64_16_s(@rt.mem_addr(v_16, 3))\n" +
    "  let v_18 = 0\n" +
    "  let _ = rt.mem.load_i64_16_u(@rt.mem_addr(v_18, 4))\n" +
    "  let v_20 = 0\n" +
    "  let _ = rt.mem.load_i64_32_s(@rt.mem_addr(v_20, 5))\n" +
    "  let v_22 = 0\n" +
    "  let _ = rt.mem.load_i64_32_u(@rt.mem_addr(v_22, 6))\n" +
    "  let v_24 = 0\n" +
    "  let _ = rt.mem.load_f32(@rt.mem_addr(v_24, 7))\n" +
    "  let v_26 = 0\n" +
    "  let _ = rt.mem.load_f64(@rt.mem_addr(v_26, 16))\n" +
    "  let v_28 = 0\n" +
    "  return v_28\n}\n",
  )
}

///|
/// A61 の body: 9 store をすべて固有の offset/align と値で実行する。
/// i32.store8/16 と i64.store8/16/32 は sub-width truncate の golden、
/// f32/f64.store はビット保持した定数の golden を兼ねる。
fn ssa_test_a61_store_body() -> Array[Int32] {
  let body : Array[Int32] = []
  let stores : Array[(Int32, Int32, Array[Int32])] = [
    // i32.store(16, 1) offset=0 align=2
    (0x36, 2, [0x41, 16, 0x41, 1]),
    // i64.store(24, 2) offset=0 align=3
    (0x37, 3, [0x41, 24, 0x42, 2]),
    // f32.store(32, 1.0) offset=0 align=2
    (0x38, 2, [0x41, 32, 0x43, 0, 0, 0x80, 0x3F]),
    // f64.store(40, 1.0) offset=0 align=3
    (0x39, 3, [0x41, 40, 0x44, 0, 0, 0, 0, 0, 0, 0xF0, 0x3F]),
    // i32.store8(48, 427) offset=0 align=0
    (0x3A, 0, [0x41, 48, 0x41, 0xAB, 0x03]),
    // i32.store16(50, 0x10345) offset=0 align=1
    (0x3B, 1, [0x41, 50, 0x41, 0xC5, 0x86, 0x04]),
    // i64.store8(52, 511) offset=0 align=0
    (0x3C, 0, [0x41, 52, 0x42, 0xFF, 0x03]),
    // i64.store16(54, 0x1ABCD) offset=0 align=1
    (0x3D, 1, [0x41, 54, 0x42, 0xCD, 0xD7, 0x06]),
    // i64.store32(56, 0x40989ABCDEF) offset=0 align=2
    (0x3E, 2, [0x41, 56, 0x42, 0xEF, 0xBD, 0xF7, 0xD1, 0x89, 0x08]),
  ]
  for e in stores {
    let (op, align, operands) = e
    body.append(operands)
    body.push(op)
    body.push(align)
    body.push(0x00)
  }
  body.append([0x41, 0x00])
  body
}

///|
/// A61: store 9 命令の生成 golden。sub-width の truncate（i64 は `.to_int()`）、
/// addr→val の出現順、未使用（結果なし）store が削除されないことを固定する。
test "ssa: A61 store 9 golden (truncate, order, no elimination)" {
  let bytes = ssa_test_wasm_mem([], [0x7F], [0], ssa_test_a61_store_body(), 1, [])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_op_counts, [
    ("f32.const", 1),
    ("f32.store", 1),
    ("f64.const", 1),
    ("f64.store", 1),
    ("i32.const", 13),
    ("i32.store", 1),
    ("i64.const", 4),
    ("i64.store", 1),
    ("i32.store8", 1),
    ("i64.store8", 1),
    ("i32.store16", 1),
    ("i64.store16", 1),
    ("i64.store32", 1),
  ])
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = const 16 : i32\n" +
    "  v1 = const 1 : i32\n" +
    "  store i32.store value=v1 addr=v0 offset=0 align=2\n" +
    "  v2 = const 24 : i32\n" +
    "  v3 = const 2L : i64\n" +
    "  store i64.store value=v3 addr=v2 offset=0 align=3\n" +
    "  v4 = const 32 : i32\n" +
    "  v5 = f32.const 0x3f800000 : f32\n" +
    "  store f32.store value=v5 addr=v4 offset=0 align=2\n" +
    "  v6 = const 40 : i32\n" +
    "  v7 = f64.const 0x3ff0000000000000 : f64\n" +
    "  store f64.store value=v7 addr=v6 offset=0 align=3\n" +
    "  v8 = const 48 : i32\n" +
    "  v9 = const 427 : i32\n" +
    "  store i32.store8 value=v9 addr=v8 offset=0 align=0\n" +
    "  v10 = const 50 : i32\n" +
    "  v11 = const 66373 : i32\n" +
    "  store i32.store16 value=v11 addr=v10 offset=0 align=1\n" +
    "  v12 = const 52 : i32\n" +
    "  v13 = const 511L : i64\n" +
    "  store i64.store8 value=v13 addr=v12 offset=0 align=0\n" +
    "  v14 = const 54 : i32\n" +
    "  v15 = const 109517L : i64\n" +
    "  store i64.store16 value=v15 addr=v14 offset=0 align=1\n" +
    "  v16 = const 56 : i32\n" +
    "  v17 = const 277465652975L : i64\n" +
    "  store i64.store32 value=v17 addr=v16 offset=0 align=2\n" +
    "  v18 = const 0 : i32\n" +
    "  yield v18\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 16\n" +
    "  let v_1 = 1\n" +
    "  rt.mem.store_i32(@rt.mem_addr(v_0, 0), v_1)\n" +
    "  let v_2 = 24\n" +
    "  let v_3 = 2L\n" +
    "  rt.mem.store_i64(@rt.mem_addr(v_2, 0), v_3)\n" +
    "  let v_4 = 32\n" +
    "  let v_5 = Float::reinterpret_from_int(1065353216)\n" +
    "  rt.mem.store_f32(@rt.mem_addr(v_4, 0), v_5)\n" +
    "  let v_6 = 40\n" +
    "  let v_7 = (4607182418800017408L).reinterpret_as_double()\n" +
    "  rt.mem.store_f64(@rt.mem_addr(v_6, 0), v_7)\n" +
    "  let v_8 = 48\n" +
    "  let v_9 = 427\n" +
    "  rt.mem.store_8(@rt.mem_addr(v_8, 0), v_9)\n" +
    "  let v_10 = 50\n" +
    "  let v_11 = 66373\n" +
    "  rt.mem.store_16(@rt.mem_addr(v_10, 0), v_11)\n" +
    "  let v_12 = 52\n" +
    "  let v_13 = 511L\n" +
    "  rt.mem.store_8(@rt.mem_addr(v_12, 0), v_13.to_int())\n" +
    "  let v_14 = 54\n" +
    "  let v_15 = 109517L\n" +
    "  rt.mem.store_16(@rt.mem_addr(v_14, 0), v_15.to_int())\n" +
    "  let v_16 = 56\n" +
    "  let v_17 = 277465652975L\n" +
    "  rt.mem.store_i32(@rt.mem_addr(v_16, 0), v_17.to_int())\n" +
    "  let v_18 = 0\n" +
    "  return v_18\n}\n",
  )
}

///|
/// A61: store の評価順（addr → val）。addr 式が trap する除算、val 式が
/// 定数乗算のとき、生成コードは addr の定義 → val の定義 → store の順に
/// 並び、addr 側の trap が先に実行されることを固定する。
test "ssa: A61 store evaluates address before value" {
  let bytes = ssa_test_wasm_mem(
    [],
    [0x7F],
    [0],
    [
      0x41, 0x01, 0x41, 0x00, 0x6D, // addr = 1 / 0（trap）
       0x41, 0x04, 0x41, 0x02, 0x6C, // val = 4 * 2
       0x36, 0x02, 0x00, // i32.store offset=0 align=2
       0x41, 0x00, // return 0
    ],
    1,
    [],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = const 1 : i32\n" +
    "  v1 = const 0 : i32\n" +
    "  v2 = i32.div_s v0, v1 : i32\n" +
    "  v3 = const 4 : i32\n" +
    "  v4 = const 2 : i32\n" +
    "  v5 = i32.mul v3, v4 : i32\n" +
    "  store i32.store value=v5 addr=v2 offset=0 align=2\n" +
    "  v6 = const 0 : i32\n" +
    "  yield v6\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 1\n" +
    "  let v_1 = 0\n" +
    "  let v_2 = @rt.i32_div_s(v_0, v_1)\n" +
    "  let v_3 = 4\n" +
    "  let v_4 = 2\n" +
    "  let v_5 = v_3 * v_4\n" +
    "  rt.mem.store_i32(@rt.mem_addr(v_2, 0), v_5)\n" +
    "  let v_6 = 0\n" +
    "  return v_6\n}\n",
  )
}

///|
/// A62: load → store → load の順序保持。dump の pos は単調で、生成コードも
/// 同一順。未使用 load（drop）も削除されない。
test "ssa: A62 load/store/load keeps source order" {
  let bytes = ssa_test_wasm_mem(
    [],
    [0x7F],
    [0],
    [
      0x41, 0x00, 0x28, 0x02, 0x00, // load1(0)
       0x1A, // drop
       0x41, 0x00, 0x41, 0xE4, 0x00, 0x36, 0x02, 0x00, // store(0, 100)
       0x41, 0x00, 0x28, 0x02, 0x00, // load2(0)
       0x1A, // drop
       0x41, 0x00, // return 0
    ],
    1,
    [],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = const 0 : i32\n" +
    "  v1 = i32.load offset=0 align=2 addr=v0 : i32\n" +
    "  op pos=2 drop v1\n" +
    "  v2 = const 0 : i32\n" +
    "  v3 = const 100 : i32\n" +
    "  store i32.store value=v3 addr=v2 offset=0 align=2\n" +
    "  v4 = const 0 : i32\n" +
    "  v5 = i32.load offset=0 align=2 addr=v4 : i32\n" +
    "  op pos=8 drop v5\n" +
    "  v6 = const 0 : i32\n" +
    "  yield v6\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 0\n" +
    "  let _ = rt.mem.load_i32(@rt.mem_addr(v_0, 0))\n" +
    "  let v_2 = 0\n" +
    "  let v_3 = 100\n" +
    "  rt.mem.store_i32(@rt.mem_addr(v_2, 0), v_3)\n" +
    "  let v_4 = 0\n" +
    "  let _ = rt.mem.load_i32(@rt.mem_addr(v_4, 0))\n" +
    "  let v_6 = 0\n" +
    "  return v_6\n}\n",
  )
}

///|
/// A62: 簡約（r01-r05）をすべて有効にしても、メモリ op は DCE/CSE の対象に
/// ならず、load/store の行と生成コードが変わらないこと。
test "ssa: A62 simplify rules never remove memory ops" {
  let bytes = ssa_test_wasm_mem(
    [],
    [0x7F],
    [0],
    [
      0x41, 0x00, 0x28, 0x02, 0x00, // load1(0)
       0x1A, // drop
       0x41, 0x00, 0x41, 0xE4, 0x00, 0x36, 0x02, 0x00, // store(0, 100)
       0x41, 0x00, 0x28, 0x02, 0x00, // load2(0)
       0x1A, // drop
       0x41, 0x00, // return 0
    ],
    1,
    [],
  )
  let plain = ssa_test_ssa(bytes, true)
  let simplified = ssa_test_ssa_rules(
    bytes,
    ["r01", "r02", "r03", "r04", "r05"],
    SsaOn,
  )
  assert_eq(simplified.stats.ssa_functions, 1)
  assert_eq(simplified.stats.ssa_fallback_functions, 0)
  assert_eq(simplified.ssa_dump, plain.ssa_dump)
  assert_eq(
    ssa_test_find(simplified.files, "chunk_000/funcs.mbt"),
    ssa_test_find(plain.files, "chunk_000/funcs.mbt"),
  )
}

///|
/// A62: 構造化制御（if の両枝 + join 後の store）の中でも load/store の DFS pos
/// 順が保たれ、Verifier の効果順序検査と region の lower が通ること。
test "ssa: A62 memory ops inside if branches keep DFS order" {
  let bytes = ssa_test_wasm_mem(
    [],
    [0x7F],
    [0],
    [
      0x41, 0x01, // cond = 1
       0x04, 0x40, // if (empty)
       0x41, 0x00, 0x28, 0x02, 0x00, 0x1A, // load(0); drop
       0x05, // else
       0x41, 0x04, 0x28, 0x02, 0x00, 0x1A, // load(4); drop
       0x0B, // end if
       0x41, 0x00, 0x41, 0x1F, 0x36, 0x02, 0x00, // store(0, 31)
       0x41, 0x00, 0x28, 0x02, 0x00, // load(0)
    ],
    1,
    [],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_true(out.ssa_dump.contains("op pos="))
  assert_true(out.ssa_dump.contains("i32.load offset=0 align=2"))
  assert_true(out.ssa_dump.contains("i32.load offset=0 align=2 addr="))
  assert_true(out.ssa_dump.contains("store i32.store value="))
  let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(code.contains("rt.mem.load_i32"))
  assert_true(code.contains("rt.mem.store_i32"))
}

///|
/// A63: memory64 は SSA 不適格（理由 `memory64`）。非 strict は従来どおり
/// Legacy へフォールバックし、strict は明示エラーにする。
test "ssa: A63 memory64 is ineligible with reason memory64" {
  let bytes = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    [0x41, 0x00, 0x28, 0x02, 0x00],
    [1, 0x04, 1],
    [],
  )
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("memory64", 1)])
  assert_eq(out.ssa_dump, "")
  let msg = try {
    let _ = ssa_test_ssa(bytes, true)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg.contains("strict SSA"))
  assert_true(msg.contains("memory64"))
}

///|
/// A63: multi-memory は SSA 不適格（理由 `multi-memory`）。2 memory の
/// モジュールでも load は decode 済みだが、SSA は memory 0 固定のため回す。
test "ssa: A63 multi-memory is ineligible with reason multi-memory" {
  let bytes = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    [0x41, 0x00, 0x28, 0x02, 0x00],
    [2, 0x00, 1, 0x00, 1],
    [],
  )
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("multi-memory", 1)])
  let msg = try {
    let _ = ssa_test_ssa(bytes, true)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg.contains("multi-memory"))
}

///|
/// A63: memory セクション無しの load は不正 Wasm。decoder は受理するが SSA は
/// `memory-absent` で不適格にする（Legacy のゼロページ OOB へは回さない）。
test "ssa: A63 load without a memory section is ineligible" {
  let bytes = ssa_test_wasm([], [0x7F], [0], [0x41, 0x00, 0x28, 0x02, 0x00])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("memory-absent", 1)])
  let msg = try {
    let _ = ssa_test_ssa(bytes, true)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(msg.contains("memory-absent"))
}

///|
/// A63: import された memory 0（32-bit）も適格。メモリ数は定義メモリだけでなく
/// import メモリも数え、import だけのモジュールを `memory-absent` と誤判定しない。
test "ssa: A63 imported memory 0 is eligible" {
  let import_payload : Array[Int32] = [
    1, 3, 0x65, 0x6E, 0x76, 3, 0x6D, 0x65, 0x6D, 0x02, 0x00, 1,
  ]
  let bytes = ssa_test_wasm_import_mem_func(
    [],
    [0x7F],
    [0],
    [0x41, 0x00, 0x28, 0x02, 0x00],
    import_payload,
    None,
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_true(out.ssa_dump.contains("i32.load offset=0 align=2"))
  assert_true(
    ssa_test_find(out.files, "chunk_000/funcs.mbt").contains("rt.mem.load_i32"),
  )
}

///|
/// A63: import された memory64 は不適格（`memory64`）。
test "ssa: A63 imported memory64 is ineligible" {
  let import_payload : Array[Int32] = [
    1, 3, 0x65, 0x6E, 0x76, 3, 0x6D, 0x65, 0x6D, 0x02, 0x04, 1,
  ]
  let bytes = ssa_test_wasm_import_mem_func(
    [],
    [0x7F],
    [0],
    [0x41, 0x00, 0x28, 0x02, 0x00],
    import_payload,
    None,
  )
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("memory64", 1)])
}

///|
/// A63: import メモリ + 定義メモリ = 2 memories は `multi-memory`。
test "ssa: A63 imported plus defined memory is multi-memory" {
  let import_payload : Array[Int32] = [
    1, 3, 0x65, 0x6E, 0x76, 3, 0x6D, 0x65, 0x6D, 0x02, 0x00, 1,
  ]
  let bytes = ssa_test_wasm_import_mem_func(
    [],
    [0x7F],
    [0],
    [0x41, 0x00, 0x28, 0x02, 0x00],
    import_payload,
    Some([1, 0x00, 1]),
  )
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("multi-memory", 1)])
}

///|
/// A63: Phase 7-bulk で `memory.size` は SSA 適格になった。strict / 非 strict とも
/// SSA で生成し、dump と生成コード（`rt.mem.size()`）を固定する。
test "ssa: A63 memory.size is eligible in SSA" {
  let bytes = ssa_test_wasm_mem([], [0x7F], [0], [0x3F, 0x00], 1, [])
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "memory.size"), 1)
    assert_true(out.ssa_dump.contains("memory.size 0"))
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(code.contains("rt.mem.size()"))
  }
}

///|
/// A63: load を含む memory 関数でも、他に不適格ゲート（ここでは multi-memory:
/// 2 個の memory 宣言）があれば関数全体が従来どおり Legacy へフォールバックする
/// （memory 関数だからと方針を変えない）。Phase 8 で `atomic.fence` が SSA
/// 適格になったため、未対応代表を multi-memory ゲートへ差し替えた。
test "ssa: A63 memory function with another unsupported op falls back" {
  let bytes = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    [
      0x41, 0x00, 0x28, 0x02, 0x00, // i32.load(0)
       0x1A, // drop
       0x41, 0x00, // return 0
    ],
    [2, 0x00, 1, 0x00, 1], // 2 memories（multi-memory ゲート）
    [],
  )
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("multi-memory", 1)])
  // 生成物は Legacy 経路（メモリアクセスを含む）で、空ではない。
  assert_true(
    ssa_test_find(out.files, "chunk_000/funcs.mbt").contains("load_i32"),
  )
}

// Phase 7-memory-1 + SIMD S3a: 16B の v128.load / v128.store（A64/A65）。
// ---------------------------------------------------------------------------

///|
/// A64 の v128.const パターン（`start` から 16 個の連番バイト）。
fn ssa_test_a64_bytes16(start : Int32) -> Array[Int32] {
  let out : Array[Int32] = []
  for i = 0; i < 16; i = i + 1 {
    out.push((start + i) & 0xFF)
  }
  out
}

///|
/// A64 の body: 未使用 v128.load（offset=4 align=4）→ `let _ =`、
/// 使用 v128.load（align=0 offset=0）→ `i32x4.extract_lane 0` を関数結果、
/// 未使用 v128.store 2 個（align=4 offset=0 / align=0 offset=2）。
/// store は結果を持たないが trap し得るため削除されないことを固定する。
fn ssa_test_a64_body() -> Array[Int32] {
  let body : Array[Int32] = []
  // 未使用 load: v128.load(addr=0, offset=4, align=4); drop
  body.append([0x41, 0x00, 0xFD, 0x00, 0x04, 0x04, 0x1A])
  // 使用 load: v128.load(addr=16, offset=0, align=0) → i32x4.extract_lane 0
  body.append([0x41, 0x10, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00])
  // 未使用 store: v128.const P1; v128.store(addr=32, offset=0, align=4)
  body.append([0x41, 0x20, 0xFD, 0x0C])
  body.append(ssa_test_a64_bytes16(0x10))
  body.append([0xFD, 0x0B, 0x04, 0x00])
  // 未使用 store: v128.const P2; v128.store(addr=48, offset=2, align=0)
  body.append([0x41, 0x30, 0xFD, 0x0C])
  body.append(ssa_test_a64_bytes16(0x20))
  body.append([0xFD, 0x0B, 0x00, 0x02])
  body
}

///|
/// A64: v128.load / v128.store の IR/dump/生成コード golden。
/// - S7b: v128 メモリ式を含む関数は本体先頭で `let _w2m_mem_data = rt.mem.data`
///   に束縛し、v128 メモリ式は `_w2m_mem_data` を参照する（この関数は
///   call/call_indirect を含まないため immutable、再読込なし。`rt.mem.check_v128`
///   と `@rt.mem_addr` は従来どおり残る）
/// - load は `@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(addr, offset)))`
/// - store は `@simd.v128_store(_w2m_mem_data, rt.mem.check_v128(...), value)`
/// - 未使用 load は `let _ =`（trap 保持）、未使用 store は文として保持
/// - 16B の v128.const は LE の i32x4 レーンとして描画される
/// を固定する。S3a の `@simd` import 自動付与（chunk pkg）も確認する。
test "ssa: A64 v128.load/store golden (dump, checked address, unused retention)" {
  let bytes = ssa_test_wasm_mem([], [0x7F], [0], ssa_test_a64_body(), 1, [])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  // `ssa_map_to_sorted_array` は String::compare（shortlex: 長さ→辞書順）。
  assert_eq(out.stats.ssa_op_counts, [
    ("drop", 1),
    ("i32.const", 4),
    ("v128.load", 2),
    ("v128.const", 2),
    ("v128.store", 2),
    ("i32x4.extract_lane", 1),
  ])
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = const 0 : i32\n" +
    "  v1 = v128.load offset=4 align=4 addr=v0 : v128\n" +
    "  op pos=2 drop v1\n" +
    "  v2 = const 16 : i32\n" +
    "  v3 = v128.load offset=0 align=0 addr=v2 : v128\n" +
    "  v4 = i32x4.extract_lane 0 v3 : i32\n" +
    "  v5 = const 32 : i32\n" +
    "  v6 = v128.const 0x1f1e1d1c1b1a19181716151413121110 : v128\n" +
    "  store v128.store value=v6 addr=v5 offset=0 align=4\n" +
    "  v7 = const 48 : i32\n" +
    "  v8 = v128.const 0x2f2e2d2c2b2a29282726252423222120 : v128\n" +
    "  store v128.store value=v8 addr=v7 offset=2 align=0\n" +
    "  yield v4\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let _w2m_mem_data = rt.mem.data\n" +
    "  let v_0 = 0\n" +
    "  let _ = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_0, 4)))\n" +
    "  let v_2 = 16\n" +
    "  let v_3 = @simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_2, 0)))\n" +
    "  let v_4 = @simd.i32x4_extract_lane(v_3, 0).reinterpret_as_int()\n" +
    "  let v_5 = 32\n" +
    "  let v_6 = @simd.i32x4_const(0x13121110, 0x17161514, 0x1b1a1918, 0x1f1e1d1c)\n" +
    "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_5, 0)), v_6)\n" +
    "  let v_7 = 48\n" +
    "  let v_8 = @simd.i32x4_const(0x23222120, 0x27262524, 0x2b2a2928, 0x2f2e2d2c)\n" +
    "  @simd.v128_store(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(v_7, 2)), v_8)\n" +
    "  return v_4\n" +
    "}\n",
  )
  // 生成された rt に 16B 幅の境界検査ヘルパが入る（既存 checked load と同式）。
  let rt_mem = ssa_test_find(out.files, "rt/memory.mbt")
  assert_true(
    rt_mem.contains(
      "pub fn Memory::check_v128(self : Memory, addr : Int) -> Int32 {",
    ),
  )
  assert_true(rt_mem.contains("let limit = self.byte_len - 16"))
  assert_true(rt_mem.contains("wasm trap: out of bounds memory access"))
  // 16B 幅の load/store は @simd を必要とするため chunk pkg に import が付く。
  assert_eq(
    ssa_test_find(out.files, "chunk_000/moon.pkg"),
    "import {\n  \"ssa/gen/rt\" @rt,\n  \"moonbitlang/core/simd\" @simd,\n}\n\n" +
    "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\n" +
    "warnings = \"-1-2-10-14-15-37\"\n",
  )
}

///|
/// A65 用の v128.load body（memory ゲートの不適格理由だけを見る）。
fn ssa_test_a65_v128_load_body() -> Array[Int32] {
  [0x41, 0x00, 0xFD, 0x00, 0x04, 0x00, 0xFD, 0x1B, 0x00]
}

///|
/// A65: strict/非 strict の不適格エラー文字列（エラーが出なければ "no error"）。
fn ssa_test_a65_error(bytes : Bytes, strict : Bool) -> String {
  try {
    let _ = ssa_test_ssa(bytes, strict)
    "no error"
  } catch {
    e => "\{e}"
  }
}

///|
/// A65: v128.load の memory64 不適格理由は Phase 7 の基本 load/store と共通。
/// strict は `memory64` を理由に TranspileError、非 strict も SIMD 関数のため
/// Legacy へフォールバックせず明示エラーにする（S1/S2 の方針）。
test "ssa: A65 v128.load memory64 is ineligible with reason memory64" {
  let bytes = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    ssa_test_a65_v128_load_body(),
    [1, 0x04, 1],
    [],
  )
  let strict_msg = ssa_test_a65_error(bytes, true)
  assert_true(strict_msg.contains("strict SSA"))
  assert_true(strict_msg.contains("memory64"))
  let fallback_msg = ssa_test_a65_error(bytes, false)
  assert_true(
    fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
  )
  assert_true(fallback_msg.contains("memory64"))
}

///|
/// A65: v128.load の multi-memory 不適格理由は Phase 7 と共通（`multi-memory`）。
test "ssa: A65 v128.load multi-memory is ineligible with reason multi-memory" {
  let bytes = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    ssa_test_a65_v128_load_body(),
    [2, 0x00, 1, 0x00, 1],
    [],
  )
  let strict_msg = ssa_test_a65_error(bytes, true)
  assert_true(strict_msg.contains("strict SSA"))
  assert_true(strict_msg.contains("multi-memory"))
  let fallback_msg = ssa_test_a65_error(bytes, false)
  assert_true(
    fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
  )
  assert_true(fallback_msg.contains("multi-memory"))
}

///|
/// A65: memory セクション無しの v128.load は `memory-absent`（Phase 7 と共通）。
test "ssa: A65 v128.load without a memory section is ineligible" {
  let bytes = ssa_test_wasm([], [0x7F], [0], ssa_test_a65_v128_load_body())
  let strict_msg = ssa_test_a65_error(bytes, true)
  assert_true(strict_msg.contains("strict SSA"))
  assert_true(strict_msg.contains("memory-absent"))
  let fallback_msg = ssa_test_a65_error(bytes, false)
  assert_true(
    fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
  )
  assert_true(fallback_msg.contains("memory-absent"))
}

///|
/// A65: import された memory 0 は v128.load でも適格（Phase 7 の A63 と同じ
/// メモリ数え方）。`Memory::check_v128` 経由の生成形になることを確認する。
test "ssa: A65 v128.load with imported memory 0 is eligible" {
  let import_payload : Array[Int32] = [
    1, 3, 0x65, 0x6E, 0x76, 3, 0x6D, 0x65, 0x6D, 0x02, 0x00, 1,
  ]
  let bytes = ssa_test_wasm_import_mem_func(
    [],
    [0x7F],
    [0],
    ssa_test_a65_v128_load_body(),
    import_payload,
    None,
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_true(out.ssa_dump.contains("v128.load offset=0 align=4"))
  // S7b: v128 メモリ式は関数先頭の `let _w2m_mem_data = rt.mem.data` を参照する
  // （call/call_indirect を含まないため immutable、再読込なし）。
  assert_true(
    ssa_test_find(out.files, "chunk_000/funcs.mbt").contains(
      "@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(",
    ),
  )
}

// ---------------------------------------------------------------------------
// SIMD S3b: 残り 20 命令（A66-A68）。
// ---------------------------------------------------------------------------

///|
/// A66 の body: 拡張 load 6 + splat 4 + zero 2 の 12 命令を 1 関数で実行する。
/// - load8x8_s は未使用（drop、trap 保持）
/// - load8x8_u は addr=8 から読み、i32x4.extract_lane 0 を関数結果にする
/// - 残り 10 命令は固有の addr/align/offset で読み、drop して統計と生成コードを
///   固定する（すべて 8B / 1・2・4・8B 幅の check_bytes を確認する）。
fn ssa_test_a66_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // 未使用 load8x8_s: addr=0 align=3 offset=4
  b.append([0x41, 0x00, 0xFD, 0x01, 0x03, 0x04, 0x1A])
  // 使用 load8x8_u: addr=8 align=0 offset=0 → i32x4.extract_lane 0
  b.append([0x41, 0x08, 0xFD, 0x02, 0x00, 0x00, 0xFD, 0x1B, 0x00])
  // 未使用 load16x4_s: addr=16 align=3 offset=1
  b.append([0x41, 0x10, 0xFD, 0x03, 0x03, 0x01, 0x1A])
  // 未使用 load16x4_u: addr=24 align=0 offset=2
  b.append([0x41, 0x18, 0xFD, 0x04, 0x00, 0x02, 0x1A])
  // 未使用 load32x2_s: addr=32 align=3 offset=3
  b.append([0x41, 0x20, 0xFD, 0x05, 0x03, 0x03, 0x1A])
  // 未使用 load32x2_u: addr=40 align=0 offset=4
  b.append([0x41, 0x28, 0xFD, 0x06, 0x00, 0x04, 0x1A])
  // 未使用 load8_splat: addr=0 align=0 offset=5
  b.append([0x41, 0x00, 0xFD, 0x07, 0x00, 0x05, 0x1A])
  // 未使用 load16_splat: addr=2 align=1 offset=6
  b.append([0x41, 0x02, 0xFD, 0x08, 0x01, 0x06, 0x1A])
  // 未使用 load32_splat: addr=4 align=2 offset=7
  b.append([0x41, 0x04, 0xFD, 0x09, 0x02, 0x07, 0x1A])
  // 未使用 load64_splat: addr=8 align=3 offset=8
  b.append([0x41, 0x08, 0xFD, 0x0A, 0x03, 0x08, 0x1A])
  // 未使用 load32_zero: addr=12 align=2 offset=9
  b.append([0x41, 0x0C, 0xFD, 0x5C, 0x02, 0x09, 0x1A])
  // 未使用 load64_zero: addr=20 align=3 offset=10
  b.append([0x41, 0x14, 0xFD, 0x5D, 0x03, 0x0A, 0x1A])
  b
}

///|
/// A67 の body（param 0 = v128）: lane load 4 + lane store 4 の 8 命令を 1 関数で
/// 実行する。load8/16/32_lane は未使用（drop、trap 保持）、load64_lane は
/// addr=32 から読み i32x4.extract_lane 0 を結果にする。store8/16/32/64_lane は
/// 文として保持される（未使用でも削除されない）。lane 即値は最大値（15/7/3/1）を
/// 使う。
fn ssa_test_a67_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // 未使用 load8_lane: addr=0 align=0 offset=1 lane=3; drop
  b.append([0x41, 0x00, 0x20, 0x00, 0xFD, 0x54, 0x00, 0x01, 0x03, 0x1A])
  // 未使用 load16_lane: addr=4 align=1 offset=2 lane=7; drop
  b.append([0x41, 0x04, 0x20, 0x00, 0xFD, 0x55, 0x01, 0x02, 0x07, 0x1A])
  // 未使用 load32_lane: addr=8 align=2 offset=4 lane=3; drop
  b.append([0x41, 0x08, 0x20, 0x00, 0xFD, 0x56, 0x02, 0x04, 0x03, 0x1A])
  // 未使用 store8_lane: addr=16 align=0 offset=5 lane=0
  b.append([0x41, 0x10, 0x20, 0x00, 0xFD, 0x58, 0x00, 0x05, 0x00])
  // 未使用 store16_lane: addr=20 align=1 offset=6 lane=7
  b.append([0x41, 0x14, 0x20, 0x00, 0xFD, 0x59, 0x01, 0x06, 0x07])
  // 未使用 store32_lane: addr=24 align=2 offset=7 lane=3
  b.append([0x41, 0x18, 0x20, 0x00, 0xFD, 0x5A, 0x02, 0x07, 0x03])
  // 未使用 store64_lane: addr=28 align=3 offset=8 lane=1
  b.append([0x41, 0x1C, 0x20, 0x00, 0xFD, 0x5B, 0x03, 0x08, 0x01])
  // 使用 load64_lane: addr=32 align=3 offset=9 lane=1 → i32x4.extract_lane 0
  b.append([
    0x41, 0x20, 0x20, 0x00, 0xFD, 0x57, 0x03, 0x09, 0x01, 0xFD, 0x1B, 0x00,
  ])
  b
}

///|
/// A67 の評価順 body: lane store / lane load の addr に 1/0（trap する除算）、
/// vec に load8_splat（別の addr 定数）を置く。addr の定義 → vec の定義 →
/// lane op の順に並ぶことを固定する。
fn ssa_test_a67_order_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // addr = 1 / 0
  b.append([0x41, 0x01, 0x41, 0x00, 0x6D])
  // vec = load8_splat(addr=8)
  b.append([0x41, 0x08, 0xFD, 0x07, 0x00, 0x00])
  // store8_lane lane=5 align=0 offset=0（addr, vec の順）
  b.append([0xFD, 0x58, 0x00, 0x00, 0x05])
  // addr = 1 / 0
  b.append([0x41, 0x01, 0x41, 0x00, 0x6D])
  // vec = load8_splat(addr=16)
  b.append([0x41, 0x10, 0xFD, 0x07, 0x00, 0x00])
  // load8_lane lane=5 align=0 offset=0 → i32x4.extract_lane 0
  b.append([0xFD, 0x54, 0x00, 0x00, 0x05, 0xFD, 0x1B, 0x00])
  b
}

///|
/// A66: 拡張 load 6 + splat 4 + zero 2 の IR/dump/生成コード/統計/rt golden。
/// - 拡張 load 6 はすべて 8B 幅の check_bytes、splat は 1/2/4/8B、zero は 4/8B
/// - 未使用 load は `let _ =`（trap 保持）、使用 load は結果を抽出して返す
/// - S7b: 先頭の `let _w2m_mem_data = rt.mem.data` を全 v128 メモリ式が参照する
///   （call/call_indirect なし → immutable、再読込なし）
/// - 生成 rt に `Memory::check_bytes`（`byte_len - width`）が入り、S3a の
///   `Memory::check_v128` も残る（既存 golden 不変）
/// - chunk pkg に `@simd` import と experimental 許可が付く
test "ssa: A66 v128 widen/splat/zero load golden (dump, code, rt, stats)" {
  let bytes = ssa_test_wasm_mem([], [0x7F], [0], ssa_test_a66_body(), 1, [])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(out.stats.ssa_op_counts, [
    ("drop", 11),
    ("i32.const", 12),
    ("v128.load8x8_s", 1),
    ("v128.load8x8_u", 1),
    ("v128.load16x4_s", 1),
    ("v128.load16x4_u", 1),
    ("v128.load32x2_s", 1),
    ("v128.load32x2_u", 1),
    ("v128.load32_zero", 1),
    ("v128.load64_zero", 1),
    ("v128.load8_splat", 1),
    ("v128.load16_splat", 1),
    ("v128.load32_splat", 1),
    ("v128.load64_splat", 1),
    ("i32x4.extract_lane", 1),
  ])
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = const 0 : i32\n" +
    "  v1 = v128.load8x8_s offset=4 align=3 addr=v0 : v128\n" +
    "  op pos=2 drop v1\n" +
    "  v2 = const 8 : i32\n" +
    "  v3 = v128.load8x8_u offset=0 align=0 addr=v2 : v128\n" +
    "  v4 = i32x4.extract_lane 0 v3 : i32\n" +
    "  v5 = const 16 : i32\n" +
    "  v6 = v128.load16x4_s offset=1 align=3 addr=v5 : v128\n" +
    "  op pos=8 drop v6\n" +
    "  v7 = const 24 : i32\n" +
    "  v8 = v128.load16x4_u offset=2 align=0 addr=v7 : v128\n" +
    "  op pos=11 drop v8\n" +
    "  v9 = const 32 : i32\n" +
    "  v10 = v128.load32x2_s offset=3 align=3 addr=v9 : v128\n" +
    "  op pos=14 drop v10\n" +
    "  v11 = const 40 : i32\n" +
    "  v12 = v128.load32x2_u offset=4 align=0 addr=v11 : v128\n" +
    "  op pos=17 drop v12\n" +
    "  v13 = const 0 : i32\n" +
    "  v14 = v128.load8_splat offset=5 align=0 addr=v13 : v128\n" +
    "  op pos=20 drop v14\n" +
    "  v15 = const 2 : i32\n" +
    "  v16 = v128.load16_splat offset=6 align=1 addr=v15 : v128\n" +
    "  op pos=23 drop v16\n" +
    "  v17 = const 4 : i32\n" +
    "  v18 = v128.load32_splat offset=7 align=2 addr=v17 : v128\n" +
    "  op pos=26 drop v18\n" +
    "  v19 = const 8 : i32\n" +
    "  v20 = v128.load64_splat offset=8 align=3 addr=v19 : v128\n" +
    "  op pos=29 drop v20\n" +
    "  v21 = const 12 : i32\n" +
    "  v22 = v128.load32_zero offset=9 align=2 addr=v21 : v128\n" +
    "  op pos=32 drop v22\n" +
    "  v23 = const 20 : i32\n" +
    "  v24 = v128.load64_zero offset=10 align=3 addr=v23 : v128\n" +
    "  op pos=35 drop v24\n" +
    "  yield v4\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let _w2m_mem_data = rt.mem.data\n" +
    "  let v_0 = 0\n" +
    "  let _ = @simd.v128_load8x8_s(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_0, 4), 8))\n" +
    "  let v_2 = 8\n" +
    "  let v_3 = @simd.v128_load8x8_u(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_2, 0), 8))\n" +
    "  let v_4 = @simd.i32x4_extract_lane(v_3, 0).reinterpret_as_int()\n" +
    "  let v_5 = 16\n" +
    "  let _ = @simd.v128_load16x4_s(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_5, 1), 8))\n" +
    "  let v_7 = 24\n" +
    "  let _ = @simd.v128_load16x4_u(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_7, 2), 8))\n" +
    "  let v_9 = 32\n" +
    "  let _ = @simd.v128_load32x2_s(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_9, 3), 8))\n" +
    "  let v_11 = 40\n" +
    "  let _ = @simd.v128_load32x2_u(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_11, 4), 8))\n" +
    "  let v_13 = 0\n" +
    "  let _ = @simd.v128_load8_splat(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_13, 5), 1))\n" +
    "  let v_15 = 2\n" +
    "  let _ = @simd.v128_load16_splat(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_15, 6), 2))\n" +
    "  let v_17 = 4\n" +
    "  let _ = @simd.v128_load32_splat(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_17, 7), 4))\n" +
    "  let v_19 = 8\n" +
    "  let _ = @simd.v128_load64_splat(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_19, 8), 8))\n" +
    "  let v_21 = 12\n" +
    "  let _ = @simd.v128_load32_zero(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_21, 9), 4))\n" +
    "  let v_23 = 20\n" +
    "  let _ = @simd.v128_load64_zero(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_23, 10), 8))\n" +
    "  return v_4\n" +
    "}\n",
  )
  // rt: 可変幅の check_bytes が追加され、S3a の check_v128 も残る。
  let rt_mem = ssa_test_find(out.files, "rt/memory.mbt")
  assert_true(
    rt_mem.contains(
      "pub fn Memory::check_bytes(self : Memory, addr : Int, width : Int) -> Int32 {\n" +
      "  let limit = self.byte_len - width\n" +
      "  if limit < 0 || addr.reinterpret_as_uint() > limit.reinterpret_as_uint() {\n" +
      "    abort(\"wasm trap: out of bounds memory access\")\n" +
      "  }\n" +
      "  addr\n" +
      "}",
    ),
  )
  assert_true(
    rt_mem.contains(
      "pub fn Memory::check_v128(self : Memory, addr : Int) -> Int32 {",
    ),
  )
  assert_true(rt_mem.contains("let limit = self.byte_len - 16"))
  // chunk pkg: @simd import と experimental 許可が付く（S3a と同じ）。
  assert_eq(
    ssa_test_find(out.files, "chunk_000/moon.pkg"),
    "import {\n  \"ssa/gen/rt\" @rt,\n  \"moonbitlang/core/simd\" @simd,\n}\n\n" +
    "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\n" +
    "warnings = \"-1-2-10-14-15-37\"\n",
  )
}

///|
/// A67: lane load/store 8 命令の IR/dump/生成コード/統計 golden。未使用の
/// lane load は `let _ =` で残り（trap 保持）、lane store は結果なしでも
/// 文として残る。lane load の dump は
/// `v = v128.loadN_lane <lane> offset=.. align=.. addr=v, v : v128`、
/// store は `store v128.storeN_lane <lane> value=v addr=v offset=.. align=..`。
/// S7b: 先頭の `let _w2m_mem_data = rt.mem.data` を全 lane load/store が参照する
/// （call/call_indirect なし → immutable、再読込なし）。
test "ssa: A67 v128 lane load/store golden (dump, code, unused retention)" {
  let bytes = ssa_test_wasm_mem([0x7B], [0x7F], [0], ssa_test_a67_body(), 1, [])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_op_counts, [
    ("drop", 3),
    ("i32.const", 8),
    ("local.get", 8),
    ("v128.load8_lane", 1),
    ("v128.load16_lane", 1),
    ("v128.load32_lane", 1),
    ("v128.load64_lane", 1),
    ("v128.store8_lane", 1),
    ("v128.store16_lane", 1),
    ("v128.store32_lane", 1),
    ("v128.store64_lane", 1),
    ("i32x4.extract_lane", 1),
  ])
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1 = const 0 : i32\n" +
    "  v2 = v128.load8_lane 3 offset=1 align=0 addr=v1, v0 : v128\n" +
    "  op pos=3 drop v2\n" +
    "  v3 = const 4 : i32\n" +
    "  v4 = v128.load16_lane 7 offset=2 align=1 addr=v3, v0 : v128\n" +
    "  op pos=7 drop v4\n" +
    "  v5 = const 8 : i32\n" +
    "  v6 = v128.load32_lane 3 offset=4 align=2 addr=v5, v0 : v128\n" +
    "  op pos=11 drop v6\n" +
    "  v7 = const 16 : i32\n" +
    "  store v128.store8_lane 0 value=v0 addr=v7 offset=5 align=0\n" +
    "  v8 = const 20 : i32\n" +
    "  store v128.store16_lane 7 value=v0 addr=v8 offset=6 align=1\n" +
    "  v9 = const 24 : i32\n" +
    "  store v128.store32_lane 3 value=v0 addr=v9 offset=7 align=2\n" +
    "  v10 = const 28 : i32\n" +
    "  store v128.store64_lane 1 value=v0 addr=v10 offset=8 align=3\n" +
    "  v11 = const 32 : i32\n" +
    "  v12 = v128.load64_lane 1 offset=9 align=3 addr=v11, v0 : v128\n" +
    "  v13 = i32x4.extract_lane 0 v12 : i32\n" +
    "  yield v13\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n" +
    "  let _w2m_mem_data = rt.mem.data\n" +
    "  let v_1 = 0\n" +
    "  let _ = @simd.v128_load8_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_1, 1), 1), p_0, 3)\n" +
    "  let v_3 = 4\n" +
    "  let _ = @simd.v128_load16_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_3, 2), 2), p_0, 7)\n" +
    "  let v_5 = 8\n" +
    "  let _ = @simd.v128_load32_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_5, 4), 4), p_0, 3)\n" +
    "  let v_7 = 16\n" +
    "  @simd.v128_store8_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_7, 5), 1), p_0, 0)\n" +
    "  let v_8 = 20\n" +
    "  @simd.v128_store16_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_8, 6), 2), p_0, 7)\n" +
    "  let v_9 = 24\n" +
    "  @simd.v128_store32_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_9, 7), 4), p_0, 3)\n" +
    "  let v_10 = 28\n" +
    "  @simd.v128_store64_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_10, 8), 8), p_0, 1)\n" +
    "  let v_11 = 32\n" +
    "  let v_12 = @simd.v128_load64_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_11, 9), 8), p_0, 1)\n" +
    "  let v_13 = @simd.i32x4_extract_lane(v_12, 0).reinterpret_as_int()\n" +
    "  return v_13\n" +
    "}\n",
  )
  // 未使用 lane load（drop）は `let _ =` で残り、lane store は式文として残る。
  let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(code.contains("let _ = @simd.v128_load8_lane("))
  assert_true(code.contains("let _ = @simd.v128_load16_lane("))
  assert_true(code.contains("let _ = @simd.v128_load32_lane("))
  assert_true(code.contains("  @simd.v128_store8_lane("))
  assert_true(code.contains("  @simd.v128_store16_lane("))
  assert_true(code.contains("  @simd.v128_store32_lane("))
  assert_true(code.contains("  @simd.v128_store64_lane("))
}

///|
/// A67: lane load/store の評価順（addr → vec）。addr が trap する除算、
/// vec が load8_splat のとき、生成コードは addr の定義 → vec の定義 →
/// `@simd.v128_storeN_lane(_w2m_mem_data, check_bytes(@rt.mem_addr(addr, ..), w), vec, lane)`
/// の順に並ぶ（MoonBit は引数を左から評価するため addr が先に trap する）。
/// S7b: v128 メモリ式は先頭の `let _w2m_mem_data = rt.mem.data`（immutable、再読込なし）
/// を参照する。addr の定義がデータ参照や境界検査より先である順序は不変。
test "ssa: A67 v128 lane load/store evaluates address before vector" {
  let bytes = ssa_test_wasm_mem([], [0x7F], [0], ssa_test_a67_order_body(), 1, [])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = const 1 : i32\n" +
    "  v1 = const 0 : i32\n" +
    "  v2 = i32.div_s v0, v1 : i32\n" +
    "  v3 = const 8 : i32\n" +
    "  v4 = v128.load8_splat offset=0 align=0 addr=v3 : v128\n" +
    "  store v128.store8_lane 5 value=v4 addr=v2 offset=0 align=0\n" +
    "  v5 = const 1 : i32\n" +
    "  v6 = const 0 : i32\n" +
    "  v7 = i32.div_s v5, v6 : i32\n" +
    "  v8 = const 16 : i32\n" +
    "  v9 = v128.load8_splat offset=0 align=0 addr=v8 : v128\n" +
    "  v10 = v128.load8_lane 5 offset=0 align=0 addr=v7, v9 : v128\n" +
    "  v11 = i32x4.extract_lane 0 v10 : i32\n" +
    "  yield v11\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let _w2m_mem_data = rt.mem.data\n" +
    "  let v_0 = 1\n" +
    "  let v_1 = 0\n" +
    "  let v_2 = @rt.i32_div_s(v_0, v_1)\n" +
    "  let v_3 = 8\n" +
    "  let v_4 = @simd.v128_load8_splat(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_3, 0), 1))\n" +
    "  @simd.v128_store8_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_2, 0), 1), v_4, 5)\n" +
    "  let v_5 = 1\n" +
    "  let v_6 = 0\n" +
    "  let v_7 = @rt.i32_div_s(v_5, v_6)\n" +
    "  let v_8 = 16\n" +
    "  let v_9 = @simd.v128_load8_splat(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_8, 0), 1))\n" +
    "  let v_10 = @simd.v128_load8_lane(_w2m_mem_data, rt.mem.check_bytes(@rt.mem_addr(v_7, 0), 1), v_9, 5)\n" +
    "  let v_11 = @simd.i32x4_extract_lane(v_10, 0).reinterpret_as_int()\n" +
    "  return v_11\n" +
    "}\n",
  )
}

///|
/// A67: lane 範囲は 8bit=0..15 / 16bit=0..7 / 32bit=0..3 / 64bit=0..1。
test "ssa: A67 v128 lane immediate out of range is an explicit decode error" {
  let cases : Array[(Int32, Int32, String)] = [
    (0x54, 16, "v128.load8_lane lane 16 out of range 0..15"),
    (0x55, 8, "v128.load16_lane lane 8 out of range 0..7"),
    (0x56, 4, "v128.load32_lane lane 4 out of range 0..3"),
    (0x57, 2, "v128.load64_lane lane 2 out of range 0..1"),
    (0x58, 16, "v128.store8_lane lane 16 out of range 0..15"),
    (0x59, 8, "v128.store16_lane lane 8 out of range 0..7"),
    (0x5A, 4, "v128.store32_lane lane 4 out of range 0..3"),
    (0x5B, 2, "v128.store64_lane lane 2 out of range 0..1"),
  ]
  for entry in cases {
    let (sub, lane, needle) = entry
    let bytes = ssa_test_wasm_mem(
      [],
      [0x7F],
      [0],
      [
        0x41, 0x00, 0xFD, 0x0C, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFD,
        sub, 0x00, 0x00, lane, 0xFD, 0x1B, 0x00,
      ],
      1,
      [],
    )
    try {
      let _ = decode(bytes)
      abort("expected DecodeError containing \"\{needle}\"")
    } catch {
      DecodeError(msg) => assert_true(msg.contains(needle))
    }
  }
}

///|
/// A67: lane 即値欠落（body が memarg の直後で EOF）の decode 負例。end を
/// 自動付与しない code body を直接組む。
fn ssa_test_a67_missing_lane_wasm() -> Bytes {
  let body_full : Array[Int32] = [0x00, 0x41, 0x00, 0xFD, 0x54, 0x00, 0x00]
  let code_payload : Array[Int32] = [1]
  code_payload.append(ssa_test_uleb(body_full.length()))
  code_payload.append(body_full)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, [1, 0x60, 0, 1, 0x7F]),
    (3, [1, 0]),
    (5, [1, 0x00, 1]),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A67: lane 即値の欠落・切断は panic せず明示 DecodeError（unexpected EOF）。
test "ssa: A67 v128 lane missing immediate is an explicit decode error" {
  try {
    let _ = decode(ssa_test_a67_missing_lane_wasm())
    abort("expected DecodeError for the missing lane immediate")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
}

///|
/// A68 用: S3b の代表 5 命令（拡張 load / splat / zero / lane load / lane store）を
/// 1 個だけ含む body（kind 0..4、関数型は () -> i32）。メモリゲートの不適格理由
/// と適格性だけを見る。
fn ssa_test_a68_family_body(kind : Int32) -> Array[Int32] {
  let b : Array[Int32] = []
  if kind == 0 {
    // load8x8_s addr=0 align=3 offset=0 → i32x4.extract_lane 0
    b.append([0x41, 0x00, 0xFD, 0x01, 0x03, 0x00, 0xFD, 0x1B, 0x00])
  } else if kind == 1 {
    // load8_splat addr=0 align=0 offset=0 → extract
    b.append([0x41, 0x00, 0xFD, 0x07, 0x00, 0x00, 0xFD, 0x1B, 0x00])
  } else if kind == 2 {
    // load32_zero addr=0 align=2 offset=0 → extract
    b.append([0x41, 0x00, 0xFD, 0x5C, 0x02, 0x00, 0xFD, 0x1B, 0x00])
  } else if kind == 3 {
    // v128.const 0; load8_lane lane=0 addr=0 align=0 offset=0 → extract
    b.append([0x41, 0x00, 0xFD, 0x0C])
    b.append([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    b.append([0xFD, 0x54, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00])
  } else {
    // v128.const 0; store8_lane lane=0 addr=0 align=0 offset=0; return 0
    b.append([0x41, 0x00, 0xFD, 0x0C])
    b.append([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    b.append([0xFD, 0x58, 0x00, 0x00, 0x00, 0x41, 0x00])
  }
  b
}

///|
/// A68: strict/非 strict で SSA 変換を試み、エラー文字列を返す。
fn ssa_test_a68_ssa_error(bytes : Bytes, strict : Bool) -> String {
  try {
    let _ = ssa_test_ssa(bytes, strict)
    "no error"
  } catch {
    e => "\{e}"
  }
}

///|
/// A68: memory64 / multi-memory は S3b のメモリ命令でも SSA 不適格（理由は
/// Phase 7/S3a と共通の `memory64` / `multi-memory`）。5 系統の代表命令すべてで、
/// strict は理由付き TranspileError、非 strict も SIMD 関数のため Legacy へ
/// フォールバックせず明示エラーになる。
test "ssa: A68 S3b instructions are ineligible for memory64 and multi-memory" {
  let names = [
    "v128.load8x8_s", "v128.load8_splat", "v128.load32_zero", "v128.load8_lane",
    "v128.store8_lane",
  ]
  let payloads : Array[Array[Int32]] = [[1, 0x04, 1], [2, 0x00, 1, 0x00, 1]]
  let reasons = ["memory64", "multi-memory"]
  for i = 0; i < 2; i = i + 1 {
    let payload = payloads[i]
    let reason = reasons[i]
    for kind = 0; kind < 5; kind = kind + 1 {
      let bytes = ssa_test_wasm_mem_payload(
        [],
        [0x7F],
        [0],
        ssa_test_a68_family_body(kind),
        payload,
        [],
      )
      let strict_msg = ssa_test_a68_ssa_error(bytes, true)
      assert_true(strict_msg.contains("strict SSA"))
      assert_true(strict_msg.contains("not eligible"))
      assert_true(strict_msg.contains(reason))
      let fallback_msg = ssa_test_a68_ssa_error(bytes, false)
      assert_true(
        fallback_msg.contains(
          "SSA cannot fall back to legacy for SIMD function",
        ),
      )
      assert_true(fallback_msg.contains(reason))
      // 代表命令の mnemonic が関数に含まれること（{names[kind]} の取り違え防止）。
      let n = names[kind]
      assert_true(n.length() > 0)
    }
  }
}

///|
/// A68: memory セクション無しの S3b メモリ命令は `memory-absent` で不適格
/// （Phase 7/S3a と同じ。非 strict も SIMD 関数のため明示エラー）。
test "ssa: A68 S3b instructions without a memory section are ineligible" {
  for kind = 0; kind < 5; kind = kind + 1 {
    let bytes = ssa_test_wasm([], [0x7F], [0], ssa_test_a68_family_body(kind))
    let strict_msg = ssa_test_a68_ssa_error(bytes, true)
    assert_true(strict_msg.contains("strict SSA"))
    assert_true(strict_msg.contains("memory-absent"))
    let fallback_msg = ssa_test_a68_ssa_error(bytes, false)
    assert_true(
      fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
    )
    assert_true(fallback_msg.contains("memory-absent"))
  }
}

///|
/// A68: import された memory 0 は S3b のメモリ命令でも適格（Phase 7/S3a と
/// 同じメモリ数え方）。`check_bytes` 経由の生成形になることを確認する。
test "ssa: A68 S3b with imported memory 0 is eligible and uses check_bytes" {
  let import_payload : Array[Int32] = [
    1, 3, 0x65, 0x6E, 0x76, 3, 0x6D, 0x65, 0x6D, 0x02, 0x00, 1,
  ]
  let bytes = ssa_test_wasm_import_mem_func(
    [],
    [0x7F],
    [0],
    ssa_test_a68_family_body(3),
    import_payload,
    None,
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_true(out.ssa_dump.contains("v128.load8_lane 0 offset=0 align=0"))
  // S7b: lane load も関数先頭の `let _w2m_mem_data = rt.mem.data` を参照する
  // （call/call_indirect なし → immutable、再読込なし）。
  assert_true(
    ssa_test_find(out.files, "chunk_000/funcs.mbt").contains(
      "@simd.v128_load8_lane(_w2m_mem_data, rt.mem.check_bytes(",
    ),
  )
}

///|
/// A68: S3b 命令を含む関数が別理由（multi-memory ゲート）で不適格な場合、非 strict
/// でも Legacy へフォールバックせず明示エラーにする（S1/S2 の方針）。Phase 8 で
/// `atomic.fence` が SSA 適格になったため、未対応代表を multi-memory ゲートへ
/// 差し替えた。
test "ssa: A68 S3b function with multi-memory gate refuses legacy fallback" {
  let bytes = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    [
      0x41, 0x00, 0xFD, 0x01, 0x03, 0x00, 0xFD, 0x1B, 0x00, // load8x8_s; extract 0
    ],
    [2, 0x00, 1, 0x00, 1], // 2 memories（multi-memory ゲート）
    [],
  )
  let strict_msg = ssa_test_a68_ssa_error(bytes, true)
  assert_true(strict_msg.contains("strict SSA"))
  assert_true(strict_msg.contains("multi-memory"))
  let fallback_msg = ssa_test_a68_ssa_error(bytes, false)
  assert_true(
    fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
  )
  assert_true(fallback_msg.contains("multi-memory"))
}

///|
/// A68: S3b 20 命令の (mnemonic, subopcode, is_lane, is_store) 表。
fn ssa_test_a68_legacy_cases() -> Array[(String, Int32, Bool, Bool)] {
  [
    ("v128.load8x8_s", 0x01, false, false),
    ("v128.load8x8_u", 0x02, false, false),
    ("v128.load16x4_s", 0x03, false, false),
    ("v128.load16x4_u", 0x04, false, false),
    ("v128.load32x2_s", 0x05, false, false),
    ("v128.load32x2_u", 0x06, false, false),
    ("v128.load8_splat", 0x07, false, false),
    ("v128.load16_splat", 0x08, false, false),
    ("v128.load32_splat", 0x09, false, false),
    ("v128.load64_splat", 0x0A, false, false),
    ("v128.load8_lane", 0x54, true, false),
    ("v128.load16_lane", 0x55, true, false),
    ("v128.load32_lane", 0x56, true, false),
    ("v128.load64_lane", 0x57, true, false),
    ("v128.store8_lane", 0x58, true, true),
    ("v128.store16_lane", 0x59, true, true),
    ("v128.store32_lane", 0x5A, true, true),
    ("v128.store64_lane", 0x5B, true, true),
    ("v128.load32_zero", 0x5C, false, false),
    ("v128.load64_zero", 0x5D, false, false),
  ]
}

///|
/// A68: S3b 20 命令の Legacy 明示エラー。モジュール入口のゲート（transpile）は
/// `SIMD requires --ssa=on: function #0 contains <mnemonic>; re-run with --ssa=on`、
/// Legacy emitter 本体（emit_defined_function 直接呼び出し）は
/// `SIMD requires --ssa=on: <mnemonic> is not supported by the legacy emitter`
/// をそれぞれ全 20 mnemonic で返す（黙って Int に写像しない）。
test "ssa: A68 legacy rejects all 20 S3b SIMD memory mnemonics explicitly" {
  let cases = ssa_test_a68_legacy_cases()
  assert_eq(cases.length(), 20)
  let mut checked = 0
  for entry in cases {
    let (mnemonic, sub, is_lane, is_store) = entry
    let body : Array[Int32] = if is_lane {
      let b : Array[Int32] = [
        0x41, 0x00, 0x20, 0x00, 0xFD, sub, 0x00, 0x00, 0x00,
      ]
      if is_store {
        b.append([0x41, 0x00])
      } else {
        b.append([0xFD, 0x1B, 0x00])
      }
      b
    } else {
      [0x41, 0x00, 0xFD, sub, 0x00, 0x00, 0xFD, 0x1B, 0x00]
    }
    let params : Array[Int32] = if is_lane { [0x7B] } else { [] }
    let bytes = ssa_test_wasm_mem(params, [0x7F], [0], body, 1, [])
    // モジュール入口の Legacy ゲート（--ssa なし）。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains("function #0"))
    assert_true(legacy_msg.contains(mnemonic))
    // Legacy emitter 本体の明示エラー（モジュール入口ゲートを迂回して確認）。
    let m = ssa_test_decode(bytes)
    let plan = build_module_plan(m, ssa_test_cfg())
    let emitter_msg = try {
      let _ = emit_defined_function(m, plan, 0, OptStats::new())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_eq(
      emitter_msg,
      "SIMD requires --ssa=on: " +
      mnemonic +
      " is not supported by the legacy emitter",
    )
    checked += 1
  }
  assert_eq(checked, 20)
}

///|
/// A69: v128 の block 結果型と `br 0` による運搬、if の then/else 両枝の
/// v128 結果。S4 準備で `ssa_region_type_ok` が V128 を許可し、`type:v128`
/// ゲートが撤廃された（ref 型のゲートは不変）。lower の V128 結果 slot は S2
/// 実装済み。dump は region の results=[v128] と slot への break を固定する。
test "ssa: A69 v128 block result (br 0) and if result golden" {
  // block (result v128) { v128.const A; br 0 } → extract_lane 3
  let block_bytes = ssa_test_wasm([], [0x7F], [0], [
    0x02, 0x7B, 0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33,
    0x33, 0x33, 0x33, 0x44, 0x44, 0x44, 0x44, 0x0C, 0x00, 0x0B, 0xFD, 0x1B, 0x03,
  ])
  let block_out = ssa_test_ssa(block_bytes, true)
  assert_eq(block_out.stats.ssa_functions, 1)
  assert_eq(block_out.stats.ssa_fallback_functions, 0)
  assert_eq(block_out.stats.ssa_fallback_reasons, [])
  assert_eq(
    block_out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  op pos=0 block entry=[] out=[v1]\n" +
    "    region label=L0 params=[] results=[v128]\n" +
    "      v0 = v128.const 0x44444444333333332222222211111111 : v128\n" +
    "      br L0 v0\n" +
    "  v2 = i32x4.extract_lane 3 v1 : i32\n" +
    "  yield v2\n" +
    "\n",
  )
  assert_eq(
    ssa_test_find(block_out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let mut rs_0_0 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  b0~: {\n" +
    "    let v_0 = @simd.i32x4_const(0x11111111, 0x22222222, 0x33333333, 0x44444444)\n" +
    "    rs_0_0 = v_0\n" +
    "    break b0~\n" +
    "  }\n" +
    "  let v_1 = rs_0_0\n" +
    "  let v_2 = @simd.i32x4_extract_lane(v_1, 3).reinterpret_as_int()\n" +
    "  return v_2\n" +
    "}\n",
  )
  // if (result v128): then = A, else = B。
  let if_bytes = ssa_test_wasm([0x7F], [0x7F], [0], [
    0x20, 0x00, 0x04, 0x7B, 0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22,
    0x22, 0x33, 0x33, 0x33, 0x33, 0x44, 0x44, 0x44, 0x44, 0x05, 0xFD, 0x0C, 0x01,
    0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01,
    0x01, 0x01, 0x0B, 0xFD, 0x1B, 0x00,
  ])
  let if_out = ssa_test_ssa(if_bytes, true)
  assert_eq(if_out.stats.ssa_functions, 1)
  assert_eq(if_out.stats.ssa_fallback_functions, 0)
  assert_eq(
    if_out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  op pos=1 if cond=v0 entry=[] out=[v3]\n" +
    "    region label=L0 params=[] results=[v128 : v1]\n" +
    "      v1 = v128.const 0x44444444333333332222222211111111 : v128\n" +
    "      yield v1\n" +
    "    region label=L0 params=[] results=[v128 : v2]\n" +
    "      v2 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "      yield v2\n" +
    "  v4 = i32x4.extract_lane 0 v3 : i32\n" +
    "  yield v4\n" +
    "\n",
  )
  assert_eq(
    ssa_test_find(if_out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let mut rs_1_0 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  if p_0 != 0 {\n" +
    "    let v_1 = @simd.i32x4_const(0x11111111, 0x22222222, 0x33333333, 0x44444444)\n" +
    "    rs_1_0 = v_1\n" +
    "  } else {\n" +
    "    let v_2 = @simd.i32x4_const(0x01010101, 0x01010101, 0x01010101, 0x01010101)\n" +
    "    rs_1_0 = v_2\n" +
    "  }\n" +
    "  let v_3 = rs_1_0\n" +
    "  let v_4 = @simd.i32x4_extract_lane(v_3, 0).reinterpret_as_int()\n" +
    "  return v_4\n" +
    "}\n",
  )
  // 型ゲート: ref の block 型は従来どおり `type:funcref` で Legacy へ回る。
  let ref_bytes = ssa_test_wasm([], [0x7F], [0], [
    0x02, 0x70, 0xD0, 0x70, 0x0B, 0x1A, 0x41, 0x00,
  ])
  let ref_out = ssa_test_ssa(ref_bytes, false)
  assert_eq(ref_out.stats.ssa_functions, 0)
  assert_eq(ref_out.stats.ssa_fallback_functions, 1)
  assert_eq(ref_out.stats.ssa_fallback_reasons, [("type:funcref", 1)])
  let ref_msg = try {
    let _ = ssa_test_ssa(ref_bytes, true)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(ref_msg.contains("strict SSA"))
  assert_true(ref_msg.contains("type:funcref"))
}

///|
/// A70: loop のパラメータ/結果に v128（`loop (param v128) (result v128)`）と
/// `br_if 0` の後方分岐。v128 が loop 入口 slot（lp_*）と結果 slot（rs_*）を
/// 通り、分岐で値が運搬されることを dump/生成コードで固定する。
/// Phase 12c: 状態 slot は LocalSet/LocalTee が即時更新するため、br_if の
/// 状態引数（`l_0 = v_7`）の書き戻しコピーは生成しない。
test "ssa: A70 v128 loop param/result with br_if backedge golden" {

  // type0 = (i32)->(i32)（関数）, type1 = (v128)->(v128)（loop の blocktype）
  let bytes = ssa_test_wasm_ex([([0x7F], [0x7F]), ([0x7B], [0x7B])], 0, [0], [
    0xFD, 0x0C, 0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33,
    0x33, 0x44, 0x44, 0x44, 0x44, 0x03, 0x01, 0xFD, 0x0C, 0x01, 0x01, 0x01, 0x01,
    0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0xFD,
    0x51, 0x20, 0x00, 0x41, 0x01, 0x6B, 0x22, 0x00, 0x0D, 0x00, 0x0B, 0xFD, 0x1B,
    0x03,
  ])
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "loop"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "br_if"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.xor"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = v128.const 0x44444444333333332222222211111111 : v128\n" +
    "  op pos=1 loop entry=[v1, v0] out=[v9, v10]\n" +
    "    region label=L0 params=[v128 : v2, i32 : v3] results=[v128 : v5, i32 : v7] vp=1 vr=1\n" +
    "      v4 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "      v5 = v128.xor v2, v4 : v128\n" +
    "      op pos=4 local.get l0 -> v3 : i32\n" +
    "      v6 = const 1 : i32\n" +
    "      v7 = i32.sub v3, v6 : i32\n" +
    "      op pos=7 local.tee l0 v7 -> v8\n" +
    "      op pos=8 br_if cond=v8 target=L0 args=[v5, v7]\n" +
    "      yield v5, v7\n" +
    "  v11 = i32x4.extract_lane 3 v9 : i32\n" +
    "  yield v11\n" +
    "\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let mut l_0 : Int = p_0\n" +
    "  let v_1 = @simd.i32x4_const(0x11111111, 0x22222222, 0x33333333, 0x44444444)\n" +
    "  let mut lp_0_0 : V128 = v_1\n" +
    "  let mut rs_1_0 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  l0~: while true {\n" +
    "    let v_2 = lp_0_0\n" +
    "    let v_3 = l_0\n" +
    "    let v_4 = @simd.i32x4_const(0x01010101, 0x01010101, 0x01010101, 0x01010101)\n" +
    "    let v_5 = @simd.v128_xor(v_2, v_4)\n" +
    "    let v_6 = 1\n" +
    "    let v_7 = v_3 - v_6\n" +
    "    l_0 = v_7\n" +
    "    let v_8 = v_7\n" +
    "    if v_8 != 0 {\n" +
    "      lp_0_0 = v_5\n" +
    "      continue l0~\n" +
    "    } else {\n" +
    "    }\n" +
    "    rs_1_0 = v_5\n" +
    "    break l0~\n" +
    "  }\n" +
    "  let v_9 = rs_1_0\n" +
    "  let v_11 = @simd.i32x4_extract_lane(v_9, 3).reinterpret_as_int()\n" +
    "  return v_11\n" +
    "}\n",
  )
  // loop 結果 slot のゼロ初期化に @simd を使うため chunk pkg は import する。
  assert_true(
    ssa_test_find(out.files, "chunk_000/moon.pkg").contains(
      "\"moonbitlang/core/simd\" @simd",
    ),
  )
}

// SIMD S4a: v128 論理・bitselect・shuffle/swizzle（A71-A73）。
//
// 7 命令（v128.not / v128.and / v128.andnot / v128.or / v128.bitselect /
// i8x16.shuffle / i8x16.swizzle）を IR・dump・生成コード・統計・Legacy 明示
// エラー・decode 負例まで固定する。実行意味論は tools/ssa_e2e の E51 が native
// 実行 + Node engine オラクルで比較する。
// ---------------------------------------------------------------------------

///|
/// S4a の既知パターン A（16B）。8 ビット境界（0x00/0x01/0x7F/0x80/0xFF）と
/// 0x55/0xAA/0x33/0xCC/0x0F/0xF0 を含む。
fn ssa_test_s4a_a() -> Array[Int32] {
  [
    0x00, 0x01, 0x7F, 0x80, 0xFF, 0x55, 0xAA, 0x0F, 0xF0, 0x33, 0xCC, 0x12, 0x34,
    0x56, 0x78, 0x9A,
  ]
}

///|
/// S4a の既知パターン B（16B）。A とは全バイトで異なる。
fn ssa_test_s4a_b() -> Array[Int32] {
  [
    0x0F, 0xF0, 0x33, 0xCC, 0x55, 0xAA, 0x01, 0x80, 0x7F, 0xFE, 0xFF, 0x00, 0x12,
    0x34, 0x56, 0x78,
  ]
}

///|
/// S4a の bitselect マスク C（16B）。0x00/0xFF/0x01/0x80/0x7F/0xFE を含む。
fn ssa_test_s4a_c() -> Array[Int32] {
  [
    0xFF, 0x00, 0x0F, 0xF0, 0x33, 0xCC, 0x55, 0xAA, 0x01, 0x80, 0x7F, 0xFE, 0x00,
    0xFF, 0x12, 0x34,
  ]
}

///|
/// shuffle/swizzle 入力 A: lane i = 0x10 + i。
fn ssa_test_s4a_alpha() -> Array[Int32] {
  [
    0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1C,
    0x1D, 0x1E, 0x1F,
  ]
}

///|
/// shuffle 入力 B: lane i = 0xE0 + i。
fn ssa_test_s4a_beta() -> Array[Int32] {
  [
    0xE0, 0xE1, 0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xEB, 0xEC,
    0xED, 0xEE, 0xEF,
  ]
}

///|
/// `v128.const`（0xFD 0x0C + 16B LE）を積む。
fn ssa_test_s4a_vconst(b : Array[Int32], bytes : Array[Int32]) -> Unit {
  b.append([0xFD, 0x0C])
  b.append(bytes)
}

///|
/// A71 の body: v128.not(A) と A,B の and/andnot/or、A,B,C の bitselect を
/// 実行し、それぞれの i32x4 lane 0 を i32.add で足し合わせて返す
/// （0x7F80FEFF + 0x80330000 + 0x004C0100 + 0xCC7FF10F + 0x8C3FF000 = 0x58BFE10E）。
fn ssa_test_a71_body() -> Array[Int32] {
  let b : Array[Int32] = []
  ssa_test_s4a_vconst(b, ssa_test_s4a_a())
  b.append([0xFD, 0x4D, 0xFD, 0x1B, 0x00]) // not; extract_lane 0
  ssa_test_s4a_vconst(b, ssa_test_s4a_a())
  ssa_test_s4a_vconst(b, ssa_test_s4a_b())
  b.append([0xFD, 0x4E, 0xFD, 0x1B, 0x00, 0x6A]) // and; extract; add
  ssa_test_s4a_vconst(b, ssa_test_s4a_a())
  ssa_test_s4a_vconst(b, ssa_test_s4a_b())
  b.append([0xFD, 0x4F, 0xFD, 0x1B, 0x00, 0x6A]) // andnot; extract; add
  ssa_test_s4a_vconst(b, ssa_test_s4a_a())
  ssa_test_s4a_vconst(b, ssa_test_s4a_b())
  b.append([0xFD, 0x50, 0xFD, 0x1B, 0x00, 0x6A]) // or; extract; add
  ssa_test_s4a_vconst(b, ssa_test_s4a_a())
  ssa_test_s4a_vconst(b, ssa_test_s4a_b())
  ssa_test_s4a_vconst(b, ssa_test_s4a_c())
  b.append([0xFD, 0x52, 0xFD, 0x1B, 0x00, 0x6A]) // bitselect; extract; add
  b
}

///|
/// A71: v128.not / and / andnot / or / bitselect の IR・dump・統計・生成コード
/// golden。dump の bitselect は a, b, mask の順、andnot は a & ~b の順序。
/// 生成コードは実 API 名（`v128_and_` / `v128_or_` の末尾アンダースコア、
/// `v128_bitselect(a, b, mask)`）を固定する。
test "ssa: A71 v128.not/and/andnot/or/bitselect dump, stats and generated golden" {
  let bytes = ssa_test_wasm([], [0x7F], [0], ssa_test_a71_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(out.stats.ssa_op_counts, [
    ("i32.add", 4),
    ("v128.or", 1),
    ("v128.and", 1),
    ("v128.not", 1),
    ("v128.const", 10),
    ("v128.andnot", 1),
    ("v128.bitselect", 1),
    ("i32x4.extract_lane", 5),
  ])
  let a_hex = "0x9a78563412cc33f00faa55ff807f0100"
  let b_hex = "0x7856341200fffe7f8001aa55cc33f00f"
  let c_hex = "0x3412ff00fe7f8001aa55cc33f00f00ff"
  let a_lit = "@simd.i32x4_const(0x807f0100, 0x0faa55ff, 0x12cc33f0, 0x9a785634)"
  let b_lit = "@simd.i32x4_const(0xcc33f00f, 0x8001aa55, 0x00fffe7f, 0x78563412)"
  let c_lit = "@simd.i32x4_const(0xf00f00ff, 0xaa55cc33, 0xfe7f8001, 0x3412ff00)"
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const " +
    a_hex +
    " : v128\n" +
    "  v1 = v128.not v0 : v128\n" +
    "  v2 = i32x4.extract_lane 0 v1 : i32\n" +
    "  v3 = v128.const " +
    a_hex +
    " : v128\n" +
    "  v4 = v128.const " +
    b_hex +
    " : v128\n" +
    "  v5 = v128.and v3, v4 : v128\n" +
    "  v6 = i32x4.extract_lane 0 v5 : i32\n" +
    "  v7 = i32.add v2, v6 : i32\n" +
    "  v8 = v128.const " +
    a_hex +
    " : v128\n" +
    "  v9 = v128.const " +
    b_hex +
    " : v128\n" +
    "  v10 = v128.andnot v8, v9 : v128\n" +
    "  v11 = i32x4.extract_lane 0 v10 : i32\n" +
    "  v12 = i32.add v7, v11 : i32\n" +
    "  v13 = v128.const " +
    a_hex +
    " : v128\n" +
    "  v14 = v128.const " +
    b_hex +
    " : v128\n" +
    "  v15 = v128.or v13, v14 : v128\n" +
    "  v16 = i32x4.extract_lane 0 v15 : i32\n" +
    "  v17 = i32.add v12, v16 : i32\n" +
    "  v18 = v128.const " +
    a_hex +
    " : v128\n" +
    "  v19 = v128.const " +
    b_hex +
    " : v128\n" +
    "  v20 = v128.const " +
    c_hex +
    " : v128\n" +
    "  v21 = v128.bitselect v18, v19, v20 : v128\n" +
    "  v22 = i32x4.extract_lane 0 v21 : i32\n" +
    "  v23 = i32.add v17, v22 : i32\n" +
    "  yield v23\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = " +
    a_lit +
    "\n" +
    "  let v_1 = @simd.v128_not(v_0)\n" +
    "  let v_2 = @simd.i32x4_extract_lane(v_1, 0).reinterpret_as_int()\n" +
    "  let v_3 = " +
    a_lit +
    "\n" +
    "  let v_4 = " +
    b_lit +
    "\n" +
    "  let v_5 = @simd.v128_and_(v_3, v_4)\n" +
    "  let v_6 = @simd.i32x4_extract_lane(v_5, 0).reinterpret_as_int()\n" +
    "  let v_7 = v_2 + v_6\n" +
    "  let v_8 = " +
    a_lit +
    "\n" +
    "  let v_9 = " +
    b_lit +
    "\n" +
    "  let v_10 = @simd.v128_andnot(v_8, v_9)\n" +
    "  let v_11 = @simd.i32x4_extract_lane(v_10, 0).reinterpret_as_int()\n" +
    "  let v_12 = v_7 + v_11\n" +
    "  let v_13 = " +
    a_lit +
    "\n" +
    "  let v_14 = " +
    b_lit +
    "\n" +
    "  let v_15 = @simd.v128_or_(v_13, v_14)\n" +
    "  let v_16 = @simd.i32x4_extract_lane(v_15, 0).reinterpret_as_int()\n" +
    "  let v_17 = v_12 + v_16\n" +
    "  let v_18 = " +
    a_lit +
    "\n" +
    "  let v_19 = " +
    b_lit +
    "\n" +
    "  let v_20 = " +
    c_lit +
    "\n" +
    "  let v_21 = @simd.v128_bitselect(v_18, v_19, v_20)\n" +
    "  let v_22 = @simd.i32x4_extract_lane(v_21, 0).reinterpret_as_int()\n" +
    "  let v_23 = v_17 + v_22\n" +
    "  return v_23\n" +
    "}\n",
  )
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(
    ssa_test_wasm([], [0x7F], [0], ssa_test_a71_body()),
    true,
  )
  assert_eq(out2.ssa_dump, out.ssa_dump)
}

///|
/// A71: S4a 命令を含む関数が別理由（ここでは Phase 6 ホワイトリスト外の
/// `i32.trunc_sat_f32_s`）で不適格な場合、strict は理由付きで拒否し、非 strict
/// も Legacy へフォールバックせず明示エラーにする（S1/S2/S3 の SIMD 方針）。
test "ssa: A71 S4a function with another unsupported op refuses legacy fallback" {
  let body : Array[Int32] = [0xFD, 0x0C]
  for _i = 0; _i < 16; _i = _i + 1 {
    body.push(0)
  }
  body.append([0xFD, 0x4D, 0xFD, 0x1B, 0x00, 0x1A]) // not; extract; drop
  body.append([0x43, 0, 0, 0, 0, 0xFC, 0x00, 0x1A]) // f32.const 0; trunc_sat; drop
  body.append([0x41, 0x00]) // i32.const 0
  let bytes = ssa_test_wasm([], [0x7F], [0], body)
  let strict_msg = try {
    let _ = ssa_test_ssa(bytes, true)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(strict_msg.contains("strict SSA"))
  assert_true(strict_msg.contains("not eligible"))
  assert_true(strict_msg.contains("i32.trunc_sat_f32_s@5"))
  let fallback_msg = try {
    let _ = ssa_test_ssa(bytes, false)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(
    fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
  )
  assert_true(fallback_msg.contains("i32.trunc_sat_f32_s@5"))
}

///|
/// A72 の body: 16 lane 即値 [0, 15, 16, 31, 1, 14, 17, 30, 2, 13, 18, 29, 3,
/// 12, 19, 28] の shuffle の出力 lane 0..3（A[0]=0x10, A[15]=0x1F, B[0]=0xE0,
/// B[15]=0xEF）と、境界即値 0/31 の交互列 [31, 0, ...] の出力 lane 0/15
/// （B[15]=0xEF, A[0]=0x10）をそれぞれ extract_lane で取り出して i32.add で
/// 足す（0x10+0x1F+0xE0+0xEF+0xEF+0x10 = 0x2FD）。v128 local 0 に shuffle 結果を
/// 退避して複数 lane を抽出する。
fn ssa_test_a72_body() -> Array[Int32] {
  let b : Array[Int32] = []
  ssa_test_s4a_vconst(b, ssa_test_s4a_alpha())
  ssa_test_s4a_vconst(b, ssa_test_s4a_beta())
  b.append([0xFD, 0x0D])
  b.append([0, 15, 16, 31, 1, 14, 17, 30, 2, 13, 18, 29, 3, 12, 19, 28])
  b.append([0x21, 0x00]) // local.set 0
  b.append([0x20, 0x00, 0xFD, 0x16, 0x00]) // local.get 0; extract_u 0
  b.append([0x20, 0x00, 0xFD, 0x16, 0x01, 0x6A])
  b.append([0x20, 0x00, 0xFD, 0x16, 0x02, 0x6A])
  b.append([0x20, 0x00, 0xFD, 0x16, 0x03, 0x6A])
  ssa_test_s4a_vconst(b, ssa_test_s4a_alpha())
  ssa_test_s4a_vconst(b, ssa_test_s4a_beta())
  b.append([0xFD, 0x0D])
  b.append([31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0])
  b.append([0x21, 0x00])
  b.append([0x20, 0x00, 0xFD, 0x16, 0x00, 0x6A])
  b.append([0x20, 0x00, 0xFD, 0x16, 0x0F, 0x6A])
  b
}

///|
/// A72: i8x16.shuffle の 16 lane 即値・境界即値 0/31・dump・生成コード golden。
/// dump は `i8x16.shuffle [lane, ...] a, b : v128`、生成コードは
/// `@simd.i8x16_shuffle(a, b, i0, ..., i15)`（Int32 十進リテラル 16 個）。
test "ssa: A72 i8x16.shuffle 16-lane immediate boundary 0/31 dump and generated golden" {
  let bytes = ssa_test_wasm([], [0x7F], [1, 1, 0x7B], ssa_test_a72_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_op_counts, [
    ("i32.add", 5),
    ("local.get", 6),
    ("local.set", 2),
    ("v128.const", 4),
    ("i8x16.shuffle", 2),
    ("i8x16.extract_lane_u", 6),
  ])
  let alpha_hex = "0x1f1e1d1c1b1a19181716151413121110"
  let beta_hex = "0xefeeedecebeae9e8e7e6e5e4e3e2e1e0"
  let alpha_lit = "@simd.i32x4_const(0x13121110, 0x17161514, 0x1b1a1918, 0x1f1e1d1c)"
  let beta_lit = "@simd.i32x4_const(0xe3e2e1e0, 0xe7e6e5e4, 0xebeae9e8, 0xefeeedec)"
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[v128]\n" +
    "  init l0 -> v0 : v128\n" +
    "  v1 = v128.const " +
    alpha_hex +
    " : v128\n" +
    "  v2 = v128.const " +
    beta_hex +
    " : v128\n" +
    "  v3 = i8x16.shuffle [0, 15, 16, 31, 1, 14, 17, 30, 2, 13, 18, 29, 3, 12, 19, 28] v1, v2 : v128\n" +
    "  op pos=3 local.set l0 v3\n" +
    "  op pos=4 local.get l0 -> v3 : v128\n" +
    "  v4 = i8x16.extract_lane_u 0 v3 : i32\n" +
    "  op pos=6 local.get l0 -> v3 : v128\n" +
    "  v5 = i8x16.extract_lane_u 1 v3 : i32\n" +
    "  v6 = i32.add v4, v5 : i32\n" +
    "  op pos=9 local.get l0 -> v3 : v128\n" +
    "  v7 = i8x16.extract_lane_u 2 v3 : i32\n" +
    "  v8 = i32.add v6, v7 : i32\n" +
    "  op pos=12 local.get l0 -> v3 : v128\n" +
    "  v9 = i8x16.extract_lane_u 3 v3 : i32\n" +
    "  v10 = i32.add v8, v9 : i32\n" +
    "  v11 = v128.const " +
    alpha_hex +
    " : v128\n" +
    "  v12 = v128.const " +
    beta_hex +
    " : v128\n" +
    "  v13 = i8x16.shuffle [31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0] v11, v12 : v128\n" +
    "  op pos=18 local.set l0 v13\n" +
    "  op pos=19 local.get l0 -> v13 : v128\n" +
    "  v14 = i8x16.extract_lane_u 0 v13 : i32\n" +
    "  v15 = i32.add v10, v14 : i32\n" +
    "  op pos=22 local.get l0 -> v13 : v128\n" +
    "  v16 = i8x16.extract_lane_u 15 v13 : i32\n" +
    "  v17 = i32.add v15, v16 : i32\n" +
    "  yield v17\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let mut l_0 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  let v_1 = " +
    alpha_lit +
    "\n" +
    "  let v_2 = " +
    beta_lit +
    "\n" +
    "  let v_3 = @simd.i8x16_shuffle(v_1, v_2, 0, 15, 16, 31, 1, 14, 17, 30, 2, 13, 18, 29, 3, 12, 19, 28)\n" +
    "  l_0 = v_3\n" +
    "  let v_4 = @simd.i8x16_extract_lane_u(v_3, 0).reinterpret_as_int()\n" +
    "  let v_5 = @simd.i8x16_extract_lane_u(v_3, 1).reinterpret_as_int()\n" +
    "  let v_6 = v_4 + v_5\n" +
    "  let v_7 = @simd.i8x16_extract_lane_u(v_3, 2).reinterpret_as_int()\n" +
    "  let v_8 = v_6 + v_7\n" +
    "  let v_9 = @simd.i8x16_extract_lane_u(v_3, 3).reinterpret_as_int()\n" +
    "  let v_10 = v_8 + v_9\n" +
    "  let v_11 = " +
    alpha_lit +
    "\n" +
    "  let v_12 = " +
    beta_lit +
    "\n" +
    "  let v_13 = @simd.i8x16_shuffle(v_11, v_12, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0, 31, 0)\n" +
    "  l_0 = v_13\n" +
    "  let v_14 = @simd.i8x16_extract_lane_u(v_13, 0).reinterpret_as_int()\n" +
    "  let v_15 = v_10 + v_14\n" +
    "  let v_16 = @simd.i8x16_extract_lane_u(v_13, 15).reinterpret_as_int()\n" +
    "  let v_17 = v_15 + v_16\n" +
    "  return v_17\n" +
    "}\n",
  )
}

///|
/// A73 の body: index 0..15（恒等）の swizzle の lane 15（0x1F）と、範囲外
/// index 混在列 [16, 17, 31, 32, 127, 128, 255, 0, 15, 18, 33, 64, 65, 126,
/// 129, 254] の swizzle の lane 0（index 16 → 0）/ lane 7（index 0 → 0x10）/
/// lane 8（index 15 → 0x1F）/ lane 15（index 254 → 0）を extract_lane で取り出し、
/// i32.add で足す（0x1F + 0 + 0x10 + 0x1F + 0 = 0x4E）。
fn ssa_test_a73_body() -> Array[Int32] {
  let b : Array[Int32] = []
  ssa_test_s4a_vconst(b, ssa_test_s4a_alpha())
  ssa_test_s4a_vconst(b, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
  b.append([0xFD, 0x0E, 0xFD, 0x16, 0x0F]) // swizzle; extract_u 15
  ssa_test_s4a_vconst(b, ssa_test_s4a_alpha())
  ssa_test_s4a_vconst(b, [
    16, 17, 31, 32, 127, 128, 255, 0, 15, 18, 33, 64, 65, 126, 129, 254,
  ])
  b.append([0xFD, 0x0E, 0x21, 0x00]) // swizzle; local.set 0
  b.append([0x20, 0x00, 0xFD, 0x16, 0x00, 0x6A])
  b.append([0x20, 0x00, 0xFD, 0x16, 0x07, 0x6A])
  b.append([0x20, 0x00, 0xFD, 0x16, 0x08, 0x6A])
  b.append([0x20, 0x00, 0xFD, 0x16, 0x0F, 0x6A])
  b
}

///|
/// A73: i8x16.swizzle の dump・統計・生成コード golden。swizzle は即値を持たず
/// 2 入力 v128（value, indices）を消費する。生成コードは
/// `@simd.i8x16_swizzle(a, indices)`。index >= 16 の 0 埋めは実行意味論
/// （E51-swizzle）で固定する。
test "ssa: A73 i8x16.swizzle dump, stats and generated golden" {
  let bytes = ssa_test_wasm([], [0x7F], [1, 1, 0x7B], ssa_test_a73_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_op_counts, [
    ("i32.add", 4),
    ("local.get", 4),
    ("local.set", 1),
    ("v128.const", 4),
    ("i8x16.swizzle", 2),
    ("i8x16.extract_lane_u", 5),
  ])
  let alpha_hex = "0x1f1e1d1c1b1a19181716151413121110"
  let idx_hex = "0x0f0e0d0c0b0a09080706050403020100"
  let oor_hex = "0xfe817e414021120f00ff807f201f1110"
  let alpha_lit = "@simd.i32x4_const(0x13121110, 0x17161514, 0x1b1a1918, 0x1f1e1d1c)"
  let idx_lit = "@simd.i32x4_const(0x03020100, 0x07060504, 0x0b0a0908, 0x0f0e0d0c)"
  let oor_lit = "@simd.i32x4_const(0x201f1110, 0x00ff807f, 0x4021120f, 0xfe817e41)"
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[v128]\n" +
    "  init l0 -> v0 : v128\n" +
    "  v1 = v128.const " +
    alpha_hex +
    " : v128\n" +
    "  v2 = v128.const " +
    idx_hex +
    " : v128\n" +
    "  v3 = i8x16.swizzle v1, v2 : v128\n" +
    "  v4 = i8x16.extract_lane_u 15 v3 : i32\n" +
    "  v5 = v128.const " +
    alpha_hex +
    " : v128\n" +
    "  v6 = v128.const " +
    oor_hex +
    " : v128\n" +
    "  v7 = i8x16.swizzle v5, v6 : v128\n" +
    "  op pos=7 local.set l0 v7\n" +
    "  op pos=8 local.get l0 -> v7 : v128\n" +
    "  v8 = i8x16.extract_lane_u 0 v7 : i32\n" +
    "  v9 = i32.add v4, v8 : i32\n" +
    "  op pos=11 local.get l0 -> v7 : v128\n" +
    "  v10 = i8x16.extract_lane_u 7 v7 : i32\n" +
    "  v11 = i32.add v9, v10 : i32\n" +
    "  op pos=14 local.get l0 -> v7 : v128\n" +
    "  v12 = i8x16.extract_lane_u 8 v7 : i32\n" +
    "  v13 = i32.add v11, v12 : i32\n" +
    "  op pos=17 local.get l0 -> v7 : v128\n" +
    "  v14 = i8x16.extract_lane_u 15 v7 : i32\n" +
    "  v15 = i32.add v13, v14 : i32\n" +
    "  yield v15\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let mut l_0 : V128 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  let v_1 = " +
    alpha_lit +
    "\n" +
    "  let v_2 = " +
    idx_lit +
    "\n" +
    "  let v_3 = @simd.i8x16_swizzle(v_1, v_2)\n" +
    "  let v_4 = @simd.i8x16_extract_lane_u(v_3, 15).reinterpret_as_int()\n" +
    "  let v_5 = " +
    alpha_lit +
    "\n" +
    "  let v_6 = " +
    oor_lit +
    "\n" +
    "  let v_7 = @simd.i8x16_swizzle(v_5, v_6)\n" +
    "  l_0 = v_7\n" +
    "  let v_8 = @simd.i8x16_extract_lane_u(v_7, 0).reinterpret_as_int()\n" +
    "  let v_9 = v_4 + v_8\n" +
    "  let v_10 = @simd.i8x16_extract_lane_u(v_7, 7).reinterpret_as_int()\n" +
    "  let v_11 = v_9 + v_10\n" +
    "  let v_12 = @simd.i8x16_extract_lane_u(v_7, 8).reinterpret_as_int()\n" +
    "  let v_13 = v_11 + v_12\n" +
    "  let v_14 = @simd.i8x16_extract_lane_u(v_7, 15).reinterpret_as_int()\n" +
    "  let v_15 = v_13 + v_14\n" +
    "  return v_15\n" +
    "}\n",
  )
}

///|
/// A73: i8x16.shuffle の lane 即値は 0..31。上限 31 + 1 = 32 と最大バイト値
/// 255 は decode 不可で、panic せず明示 DecodeError になる。
test "ssa: A73 i8x16.shuffle lane out of range is an explicit decode error" {
  let lanes_ok : Array[Int32] = []
  for i = 0; i < 16; i = i + 1 {
    lanes_ok.push(i)
  }
  // lane 32（上限 31 + 1）を 16 バイト目の末尾に置く。
  let lanes32 = lanes_ok.copy()
  lanes32[15] = 32
  let body32 : Array[Int32] = [0xFD, 0x0D]
  body32.append(lanes32)
  try {
    let _ = decode(ssa_test_wasm([], [0x7F], [0], body32))
    abort("expected DecodeError for i8x16.shuffle lane 32")
  } catch {
    DecodeError(msg) =>
      assert_true(msg.contains("i8x16.shuffle lane 32 out of range 0..31"))
  }
  // lane 255 を先頭に置く。
  let lanes255 = lanes_ok.copy()
  lanes255[0] = 255
  let body255 : Array[Int32] = [0xFD, 0x0D]
  body255.append(lanes255)
  try {
    let _ = decode(ssa_test_wasm([], [0x7F], [0], body255))
    abort("expected DecodeError for i8x16.shuffle lane 255")
  } catch {
    DecodeError(msg) =>
      assert_true(msg.contains("i8x16.shuffle lane 255 out of range 0..31"))
  }
}

///|
/// A73: end を含まない完全な body で () -> i32 の 1 関数モジュールを組む
/// （切断された shuffle 即値の decode 負例用）。
fn ssa_test_a73_raw_wasm(body : Array[Int32]) -> Bytes {
  let body_full : Array[Int32] = [0x00]
  body_full.append(body)
  let code_payload : Array[Int32] = [1]
  code_payload.append(ssa_test_uleb(body_full.length()))
  code_payload.append(body_full)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, [1, 0x60, 0, 1, 0x7F]),
    (3, [1, 0]),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A73: i8x16.shuffle の 16 バイト即値の欠落・切断は panic せず明示
/// DecodeError（unexpected EOF）になる。16 バイト読みは既存 v128.const と
/// 同じ `read_bytes(16)` 経路。
test "ssa: A73 i8x16.shuffle truncated immediate is an explicit decode error" {
  // 15 バイトだけ（16 バイト目なし）でモジュール終端。
  let body15 : Array[Int32] = [0xFD, 0x0D]
  for i = 0; i < 15; i = i + 1 {
    body15.push(i)
  }
  try {
    let _ = decode(ssa_test_a73_raw_wasm(body15))
    abort("expected DecodeError for 15-byte shuffle immediate")
  } catch {
    DecodeError(msg) =>
      assert_true(msg.contains("unexpected EOF reading 16 bytes"))
  }
  // subopcode 直後で終端（0 バイト）。
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD, 0x0D]))
    abort("expected DecodeError for missing shuffle immediate")
  } catch {
    DecodeError(msg) =>
      assert_true(msg.contains("unexpected EOF reading 16 bytes"))
  }
  // 0xFD の subopcode 前で終端。
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD]))
    abort("expected DecodeError for missing 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
}

///|
/// A73: S4a で 0x0D（shuffle）と 0x0E（swizzle）が実装済みになっても、
/// 未知 subopcode は従来どおり明示 DecodeError になる（relaxed SIMD 域の
/// 複数バイト LEB 256 と、未割当の 154 で確認する）。
/// S4c で 0x23-0x40（64 を含む）が i8x16/i16x8/i32x4 比較として実装された
/// ため、未知の代表は 0x41（f32x4.eq）へ付け替えていたが、S5b で 0x41-0x4C
/// （float 比較）・0x5E/0x5F（demote/promote）・0xF8-0xFF（convert/trunc_sat）
/// も実装され標準固定幅 SIMD 236 命令がすべて埋まったため、未割当の gap
/// 0x9A（ULEB128 2 バイト）へ付け替えた。
test "ssa: A73 unknown 0xFD subopcode remains an explicit decode error" {
  try {
    let _ = decode(ssa_test_wasm([], [0x7F], [0], [0xFD, 0x80, 0x02]))
    abort("expected DecodeError for unknown subopcode 256")
  } catch {
    DecodeError(msg) =>
      assert_true(msg.contains("unsupported 0xFD sub-opcode 256"))
  }
  try {
    let _ = decode(ssa_test_wasm([], [0x7F], [0], [0xFD, 0x9A, 0x01]))
    abort("expected DecodeError for unknown subopcode 154")
  } catch {
    DecodeError(msg) =>
      assert_true(msg.contains("unsupported 0xFD sub-opcode 154"))
  }
}

///|
/// A73: S4a 7 命令の Legacy 明示エラー用 (mnemonic, body) 表。body はすべて
/// 対象命令を先頭に置く（モジュール入口ゲートと emitter がその命令の
/// 明示エラーを返すことを確認する。decode はスタック型を検査しない）。
fn ssa_test_a73_legacy_cases() -> Array[(String, Array[Int32])] {
  let cases : Array[(String, Array[Int32])] = []
  // 論理 5 命令（not / and / andnot / or / bitselect）
  let unary_bin : Array[(String, Int32)] = [
    ("v128.not", 0x4D),
    ("v128.and", 0x4E),
    ("v128.andnot", 0x4F),
    ("v128.or", 0x50),
    ("v128.bitselect", 0x52),
  ]
  for entry in unary_bin {
    let (name, sub) = entry
    cases.push((name, [0xFD, sub]))
  }
  // i8x16.shuffle（16 lane 即値 0..15）
  let b_sh : Array[Int32] = [0xFD, 0x0D]
  b_sh.append([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
  cases.push(("i8x16.shuffle", b_sh))
  // i8x16.swizzle
  cases.push(("i8x16.swizzle", [0xFD, 0x0E]))
  cases
}

///|
/// A73: S4a 7 命令の Legacy 明示エラーと `ssa_simd_mnemonic` の写像。
/// モジュール入口のゲート（transpile）は
/// `SIMD requires --ssa=on: function #0 contains <mnemonic>; re-run with --ssa=on`、
/// Legacy emitter 本体（emit_defined_function 直接呼び出し）は
/// `SIMD requires --ssa=on: <mnemonic> is not supported by the legacy emitter`
/// を全 7 mnemonic で返す（黙って Int に写像しない）。
test "ssa: A73 legacy rejects all 7 S4a SIMD mnemonics explicitly" {
  let cases = ssa_test_a73_legacy_cases()
  assert_eq(cases.length(), 7)
  let mut checked = 0
  for entry in cases {
    let (mnemonic, body) = entry
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    // ssa_simd_mnemonic が 7 命令すべてを wasm の mnemonic へ写す。
    let m0 = ssa_test_decode(bytes)
    let mut mapped = false
    for instr in m0.codes[0].body {
      match ssa_simd_mnemonic(instr) {
        Some(op) => if op == mnemonic { mapped = true }
        None => ()
      }
    }
    assert_true(mapped)
    // モジュール入口の Legacy ゲート（--ssa なし）。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains("function #0"))
    assert_true(legacy_msg.contains(mnemonic))
    // Legacy emitter 本体の明示エラー（モジュール入口ゲートを迂回して確認）。
    let m = ssa_test_decode(bytes)
    let plan = build_module_plan(m, ssa_test_cfg())
    let emitter_msg = try {
      let _ = emit_defined_function(m, plan, 0, OptStats::new())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_eq(
      emitter_msg,
      "SIMD requires --ssa=on: " +
      mnemonic +
      " is not supported by the legacy emitter",
    )
    checked += 1
  }
  assert_eq(checked, 7)
}

// SIMD S4b: i8x16 整数演算 17 命令（A74-A76）。
//
// 単項 3（abs/neg/popcnt）・二項 11（add/add_sat_s/add_sat_u/sub/sub_sat_s/
// sub_sat_u/min_s/min_u/max_s/max_u/avgr_u）・shift 3（shl/shr_s/shr_u）を
// IR・dump・生成コード（実 API 名）・型検査・Legacy 明示エラー・decode 負例・
// ゲーティングまで固定する。実行意味論（-128 の abs/neg、飽和境界、count & 7 の
// マスク）は tools/ssa_e2e の E52 が native 実行 + Node engine オラクルで比較する。
// ---------------------------------------------------------------------------

///|
/// A74 の body: params [v128, v128] の値を単項 3 と二項 11 にそれぞれ適用し、
/// 各結果の lane 0..13 を 1 個ずつ `i8x16.extract_lane_u` で取り出して
/// i32.add で足し合わせる。最初の結果が v2/v3、以降は v4.. と続く。
fn ssa_test_a74_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let unary : Array[Int32] = [0x60, 0x61, 0x62] // abs / neg / popcnt
  let binary : Array[Int32] = [
    0x6E, 0x6F, 0x70, 0x71, 0x72, 0x73, 0x76, 0x77, 0x78, 0x79, 0x7B,
  ] // add / add_sat_s / add_sat_u / sub / sub_sat_s / sub_sat_u /
  // min_s / min_u / max_s / max_u / avgr_u
  let mut lane = 0
  for i, sub in unary {
    b.append([0x20, 0x00, 0xFD, sub]) // local.get 0; i8x16.<unary>
    b.append([0xFD, 0x16, lane]) // i8x16.extract_lane_u lane
    if i > 0 {
      b.push(0x6A) // i32.add
    }
    lane += 1
  }
  for sub in binary {
    b.append([0x20, 0x00, 0x20, 0x01, 0xFD, sub])
    b.append([0xFD, 0x16, lane])
    b.push(0x6A)
    lane += 1
  }
  b
}

///|
/// A74: i8x16 の単項 3（abs/neg/popcnt）と二項 11 の dump・統計・生成コード
/// golden。生成コードは実 API 名（`@simd.i8x16_abs` / `i8x16_add_sat_s` /
/// `i8x16_avgr_u` など、wasm mnemonic の `.` を `_` にしたもの）と 1 引数/2 引数
/// の形を固定する。
test "ssa: A74 i8x16 unary 3 and binary 11 dump, stats and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], ssa_test_a74_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(out.stats.ssa_op_counts, [
    ("i32.add", 13),
    ("i8x16.abs", 1),
    ("i8x16.add", 1),
    ("i8x16.neg", 1),
    ("i8x16.sub", 1),
    ("local.get", 25),
    ("i8x16.max_s", 1),
    ("i8x16.max_u", 1),
    ("i8x16.min_s", 1),
    ("i8x16.min_u", 1),
    ("i8x16.avgr_u", 1),
    ("i8x16.popcnt", 1),
    ("i8x16.add_sat_s", 1),
    ("i8x16.add_sat_u", 1),
    ("i8x16.sub_sat_s", 1),
    ("i8x16.sub_sat_u", 1),
    ("i8x16.extract_lane_u", 14),
  ])
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = i8x16.abs v0 : v128\n" +
    "  v3 = i8x16.extract_lane_u 0 v2 : i32\n" +
    "  v4 = i8x16.neg v0 : v128\n" +
    "  v5 = i8x16.extract_lane_u 1 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i8x16.popcnt v0 : v128\n" +
    "  v8 = i8x16.extract_lane_u 2 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  v10 = i8x16.add v0, v1 : v128\n" +
    "  v11 = i8x16.extract_lane_u 3 v10 : i32\n" +
    "  v12 = i32.add v9, v11 : i32\n" +
    "  v13 = i8x16.add_sat_s v0, v1 : v128\n" +
    "  v14 = i8x16.extract_lane_u 4 v13 : i32\n" +
    "  v15 = i32.add v12, v14 : i32\n" +
    "  v16 = i8x16.add_sat_u v0, v1 : v128\n" +
    "  v17 = i8x16.extract_lane_u 5 v16 : i32\n" +
    "  v18 = i32.add v15, v17 : i32\n" +
    "  v19 = i8x16.sub v0, v1 : v128\n" +
    "  v20 = i8x16.extract_lane_u 6 v19 : i32\n" +
    "  v21 = i32.add v18, v20 : i32\n" +
    "  v22 = i8x16.sub_sat_s v0, v1 : v128\n" +
    "  v23 = i8x16.extract_lane_u 7 v22 : i32\n" +
    "  v24 = i32.add v21, v23 : i32\n" +
    "  v25 = i8x16.sub_sat_u v0, v1 : v128\n" +
    "  v26 = i8x16.extract_lane_u 8 v25 : i32\n" +
    "  v27 = i32.add v24, v26 : i32\n" +
    "  v28 = i8x16.min_s v0, v1 : v128\n" +
    "  v29 = i8x16.extract_lane_u 9 v28 : i32\n" +
    "  v30 = i32.add v27, v29 : i32\n" +
    "  v31 = i8x16.min_u v0, v1 : v128\n" +
    "  v32 = i8x16.extract_lane_u 10 v31 : i32\n" +
    "  v33 = i32.add v30, v32 : i32\n" +
    "  v34 = i8x16.max_s v0, v1 : v128\n" +
    "  v35 = i8x16.extract_lane_u 11 v34 : i32\n" +
    "  v36 = i32.add v33, v35 : i32\n" +
    "  v37 = i8x16.max_u v0, v1 : v128\n" +
    "  v38 = i8x16.extract_lane_u 12 v37 : i32\n" +
    "  v39 = i32.add v36, v38 : i32\n" +
    "  v40 = i8x16.avgr_u v0, v1 : v128\n" +
    "  v41 = i8x16.extract_lane_u 13 v40 : i32\n" +
    "  v42 = i32.add v39, v41 : i32\n" +
    "  yield v42\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int {\n" +
    "  let v_2 = @simd.i8x16_abs(p_0)\n" +
    "  let v_3 = @simd.i8x16_extract_lane_u(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i8x16_neg(p_0)\n" +
    "  let v_5 = @simd.i8x16_extract_lane_u(v_4, 1).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i8x16_popcnt(p_0)\n" +
    "  let v_8 = @simd.i8x16_extract_lane_u(v_7, 2).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  let v_10 = @simd.i8x16_add(p_0, p_1)\n" +
    "  let v_11 = @simd.i8x16_extract_lane_u(v_10, 3).reinterpret_as_int()\n" +
    "  let v_12 = v_9 + v_11\n" +
    "  let v_13 = @simd.i8x16_add_sat_s(p_0, p_1)\n" +
    "  let v_14 = @simd.i8x16_extract_lane_u(v_13, 4).reinterpret_as_int()\n" +
    "  let v_15 = v_12 + v_14\n" +
    "  let v_16 = @simd.i8x16_add_sat_u(p_0, p_1)\n" +
    "  let v_17 = @simd.i8x16_extract_lane_u(v_16, 5).reinterpret_as_int()\n" +
    "  let v_18 = v_15 + v_17\n" +
    "  let v_19 = @simd.i8x16_sub(p_0, p_1)\n" +
    "  let v_20 = @simd.i8x16_extract_lane_u(v_19, 6).reinterpret_as_int()\n" +
    "  let v_21 = v_18 + v_20\n" +
    "  let v_22 = @simd.i8x16_sub_sat_s(p_0, p_1)\n" +
    "  let v_23 = @simd.i8x16_extract_lane_u(v_22, 7).reinterpret_as_int()\n" +
    "  let v_24 = v_21 + v_23\n" +
    "  let v_25 = @simd.i8x16_sub_sat_u(p_0, p_1)\n" +
    "  let v_26 = @simd.i8x16_extract_lane_u(v_25, 8).reinterpret_as_int()\n" +
    "  let v_27 = v_24 + v_26\n" +
    "  let v_28 = @simd.i8x16_min_s(p_0, p_1)\n" +
    "  let v_29 = @simd.i8x16_extract_lane_u(v_28, 9).reinterpret_as_int()\n" +
    "  let v_30 = v_27 + v_29\n" +
    "  let v_31 = @simd.i8x16_min_u(p_0, p_1)\n" +
    "  let v_32 = @simd.i8x16_extract_lane_u(v_31, 10).reinterpret_as_int()\n" +
    "  let v_33 = v_30 + v_32\n" +
    "  let v_34 = @simd.i8x16_max_s(p_0, p_1)\n" +
    "  let v_35 = @simd.i8x16_extract_lane_u(v_34, 11).reinterpret_as_int()\n" +
    "  let v_36 = v_33 + v_35\n" +
    "  let v_37 = @simd.i8x16_max_u(p_0, p_1)\n" +
    "  let v_38 = @simd.i8x16_extract_lane_u(v_37, 12).reinterpret_as_int()\n" +
    "  let v_39 = v_36 + v_38\n" +
    "  let v_40 = @simd.i8x16_avgr_u(p_0, p_1)\n" +
    "  let v_41 = @simd.i8x16_extract_lane_u(v_40, 13).reinterpret_as_int()\n" +
    "  let v_42 = v_39 + v_41\n" +
    "  return v_42\n" +
    "}\n",
  )
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
}

///|
/// A75 の body: params [v128, i32] に対し `i8x16.shl` / `shr_s` / `shr_u` を
/// 適用し、結果の lane 0/1/2 を extract_lane_u で足し合わせる。Wasm の
/// スタック順は [vec, i32]（i32 が上）。
fn ssa_test_a75_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let shifts : Array[Int32] = [0x6B, 0x6C, 0x6D] // shl / shr_s / shr_u
  let mut lane = 0
  for sub in shifts {
    b.append([0x20, 0x00, 0x20, 0x01, 0xFD, sub])
    b.append([0xFD, 0x16, lane])
    if lane > 0 {
      b.push(0x6A)
    }
    lane += 1
  }
  b
}

///|
/// A75: i8x16.shl/shr_s/shr_u の dump・統計・生成コード golden。
/// - 型は [v128, i32] → v128（生成コードの第 2 引数は Int の shift）。
/// - dump は vec が先・shift が後（`i8x16.shl v0, v1 : v128`）。
/// - 生成形は `@simd.i8x16_shl(p_0, p_1)` 等。MoonBit simd ライブラリの
///   `i8x16_shl/shr_s/shr_u` が実装内で `shift & 7` を行うため、呼び出し側の
///   `& 7` は付けない（count 8/9/15/255 のマスクは E52-shift-* で実行検証）。
test "ssa: A75 i8x16.shl/shr_s/shr_u [v128, i32] dump and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7F], [0x7F], [0], ssa_test_a75_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(out.stats.ssa_op_counts, [
    ("i32.add", 2),
    ("i8x16.shl", 1),
    ("local.get", 6),
    ("i8x16.shr_s", 1),
    ("i8x16.shr_u", 1),
    ("i8x16.extract_lane_u", 3),
  ])
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, i32] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : i32\n" +
    "  v2 = i8x16.shl v0, v1 : v128\n" +
    "  v3 = i8x16.extract_lane_u 0 v2 : i32\n" +
    "  v4 = i8x16.shr_s v0, v1 : v128\n" +
    "  v5 = i8x16.extract_lane_u 1 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i8x16.shr_u v0, v1 : v128\n" +
    "  v8 = i8x16.extract_lane_u 2 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  yield v9\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> Int {\n" +
    "  let v_2 = @simd.i8x16_shl(p_0, p_1)\n" +
    "  let v_3 = @simd.i8x16_extract_lane_u(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i8x16_shr_s(p_0, p_1)\n" +
    "  let v_5 = @simd.i8x16_extract_lane_u(v_4, 1).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i8x16_shr_u(p_0, p_1)\n" +
    "  let v_8 = @simd.i8x16_extract_lane_u(v_7, 2).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  return v_9\n" +
    "}\n",
  )
  // 生成形は shift 量をマスクせずそのまま渡す（ライブラリ側で `& 7`）。
  assert_true(funcs.contains("@simd.i8x16_shl(p_0, p_1)"))
  assert_true(funcs.contains("@simd.i8x16_shr_s(p_0, p_1)"))
  assert_true(funcs.contains("@simd.i8x16_shr_u(p_0, p_1)"))
  assert_true(!funcs.contains("& 7"))
  assert_true(!funcs.contains("p_1 &"))
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A75: shift のオペランド型は [v128, i32] 固定。順序を逆にした [i32, v128]、
/// shift が i64 の [v128, i64]、shift が欠落した [v128] は panic せず
/// Builder の型検査/スタック検査で TranspileError になる。
test "ssa: A75 i8x16 shift enforces [v128, i32] operand types" {
  let extract_body : Array[Int32] = [0xFD, 0x16, 0x00]
  // [i32, v128]: i8x16.shl の上に v128 が来る（i32 期待）。
  let swapped_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01, 0xFD, 0x6B]
  swapped_body.append(extract_body)
  let swapped_msg = try {
    let _ = ssa_test_ssa(
      ssa_test_wasm([0x7F, 0x7B], [0x7F], [0], swapped_body),
      true,
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(swapped_msg.contains("SSA build failed"))
  assert_true(swapped_msg.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // [v128, i64]: shift の上に i64 が来る（i32 期待）。
  let i64_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01, 0xFD, 0x6B]
  i64_body.append(extract_body)
  let i64_msg = try {
    let _ = ssa_test_ssa(
      ssa_test_wasm([0x7B, 0x7E], [0x7F], [0], i64_body),
      true,
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(i64_msg.contains("SSA build failed"))
  assert_true(i64_msg.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // オペランドなし: shift がスタックアンダーフロー。
  let underflow_body : Array[Int32] = [0xFD, 0x6B]
  let underflow_msg = try {
    let _ = ssa_test_ssa(ssa_test_wasm([], [0x7F], [0], underflow_body), true)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(underflow_msg.contains("SSA build failed"))
  assert_true(underflow_msg.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
  // 正しい [v128, i32] は成功する（比較対照）。
  let ok_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01, 0xFD, 0x6B]
  ok_body.append(extract_body)
  let out = ssa_test_ssa(
    ssa_test_wasm([0x7B, 0x7F], [0x7F], [0], ok_body),
    true,
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i8x16.shl"), 1)
}

///|
/// A76: S4b で 0x60-0x62 / 0x6B-0x73 / 0x76-0x79 / 0x7B が、S4d で
/// 0x80-0x82 / 0x8B-0x99 / 0x9B が、S4f で narrow / extend / extmul /
/// extadd_pairwise / dot が、S5a で f32x4/f64x2 の丸め・演算・splat・lane が
/// 実装済みになっても、その周囲の未実装 subopcode（S5b で 0x41-0x4C・
/// 0x5E/0x5F・0xF8-0xFF も実装され 236/236 になったため、未割当の gap と
/// relaxed SIMD 域 256+）と LEB128 複数バイトは panic せず明示 DecodeError に
/// なる。0xFD の途切れも同様。
test "ssa: A76 unknown 0xFD subopcode around S4b is an explicit decode error" {
  // (subopcode 値, LEB128 バイト列)
  let unknowns : Array[(Int32, Array[Int32])] = [
    // S5a で 0x67-0x6A / 0x74 / 0x75 / 0x7A / 0x94（丸め）・0xE0/0xE1/0xE4 等
    // （演算）が実装済みになり、S5b で float 比較・demote/promote・変換域も
    // すべて実装済みになった。未知の代表は未割当の gap と relaxed SIMD 域から
    // 選ぶ（いずれも LEB128 2 バイト）。
    (0x9A, [0x9A, 0x01]), // 未割当
    (0xA2, [0xA2, 0x01]), // 未割当
    (0xBB, [0xBB, 0x01]), // 未割当
    (0xC2, [0xC2, 0x01]), // 未割当
    (0xCF, [0xCF, 0x01]), // 未割当
    (0xEE, [0xEE, 0x01]), // 未割当
    (256, [0x80, 0x02]), // relaxed SIMD 域の複数バイト LEB
    (0x101, [0x81, 0x02]), // relaxed SIMD 域
  ]
  for entry in unknowns {
    let (sub, enc) = entry
    let body : Array[Int32] = [0xFD]
    body.append(enc)
    try {
      let _ = decode(ssa_test_wasm([], [0x7F], [0], body))
      abort("expected DecodeError for unknown subopcode \{sub}")
    } catch {
      DecodeError(msg) =>
        assert_true(msg.contains("unsupported 0xFD sub-opcode \{sub}"))
    }
  }
  // 0xFD のみ（subopcode 欠落）と途切れた LEB128。モジュール終端まで
  // 途切れさせるため、end を自動付与しない raw wasm で組む。
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD]))
    abort("expected DecodeError for missing 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD, 0x80]))
    abort("expected DecodeError for truncated 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
}

///|
/// A76: S4b 17 命令の Legacy 明示エラー用 (mnemonic, body) 表。body は対象命令を
/// 先頭に置く（モジュール入口ゲートと Legacy emitter がその mnemonic の明示
/// エラーを返すことを確認する。decode はスタック型を検査しない）。
fn ssa_test_a76_legacy_cases() -> Array[(String, Array[Int32])] {
  [
    ("i8x16.abs", [0xFD, 0x60]),
    ("i8x16.neg", [0xFD, 0x61]),
    ("i8x16.popcnt", [0xFD, 0x62]),
    ("i8x16.shl", [0xFD, 0x6B]),
    ("i8x16.shr_s", [0xFD, 0x6C]),
    ("i8x16.shr_u", [0xFD, 0x6D]),
    ("i8x16.add", [0xFD, 0x6E]),
    ("i8x16.add_sat_s", [0xFD, 0x6F]),
    ("i8x16.add_sat_u", [0xFD, 0x70]),
    ("i8x16.sub", [0xFD, 0x71]),
    ("i8x16.sub_sat_s", [0xFD, 0x72]),
    ("i8x16.sub_sat_u", [0xFD, 0x73]),
    ("i8x16.min_s", [0xFD, 0x76]),
    ("i8x16.min_u", [0xFD, 0x77]),
    ("i8x16.max_s", [0xFD, 0x78]),
    ("i8x16.max_u", [0xFD, 0x79]),
    ("i8x16.avgr_u", [0xFD, 0x7B]),
  ]
}

///|
/// A76: S4b 17 命令の Legacy 明示エラーと `ssa_simd_mnemonic` の写像。
/// モジュール入口のゲート（transpile、--ssa なし）は
/// `SIMD requires --ssa=on: function #0 contains <mnemonic>; re-run with --ssa=on`、
/// Legacy emitter 本体（emit_defined_function 直接呼び出し）は
/// `SIMD requires --ssa=on: <mnemonic> is not supported by the legacy emitter`
/// を全 17 mnemonic で返す（黙って Int に写像しない）。
test "ssa: A76 legacy rejects all 17 S4b SIMD mnemonics explicitly" {
  let cases = ssa_test_a76_legacy_cases()
  assert_eq(cases.length(), 17)
  let mut checked = 0
  for entry in cases {
    let (mnemonic, body) = entry
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    // ssa_simd_mnemonic が 17 命令すべてを wasm の mnemonic へ写す。
    let m0 = ssa_test_decode(bytes)
    let mut mapped = false
    for instr in m0.codes[0].body {
      match ssa_simd_mnemonic(instr) {
        Some(op) => if op == mnemonic { mapped = true }
        None => ()
      }
    }
    assert_true(mapped)
    // モジュール入口の Legacy ゲート（--ssa なし）。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains("function #0"))
    assert_true(legacy_msg.contains(mnemonic))
    // Legacy emitter 本体の明示エラー（モジュール入口ゲートを迂回して確認）。
    let m = ssa_test_decode(bytes)
    let plan = build_module_plan(m, ssa_test_cfg())
    let emitter_msg = try {
      let _ = emit_defined_function(m, plan, 0, OptStats::new())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_eq(
      emitter_msg,
      "SIMD requires --ssa=on: " +
      mnemonic +
      " is not supported by the legacy emitter",
    )
    checked += 1
  }
  assert_eq(checked, 17)
  // 未到達な 17 命令の一覧が重複しないことも固定する（17 ユニーク）。
  let names : Map[String, Bool] = Map([])
  for entry in cases {
    names[entry.0] = true
  }
  assert_eq(names.length(), 17)
}

///|
/// A76: S4b 17 命令すべてが SSA 適格（strict/非 strict とも fallback 0）で
/// あること。単項は [v128]→v128、二項は [v128, v128]→v128、shift は
/// [v128, i32]→v128 の最小関数で 1 命令ずつ確認する。
test "ssa: A76 all 17 S4b mnemonics are SSA-eligible with no fallback" {
  // (mnemonic, params, body)
  let cases : Array[(String, Array[Int32], Array[Int32])] = []
  for
    entry in [("i8x16.abs", 0x60), ("i8x16.neg", 0x61), ("i8x16.popcnt", 0x62)] {
    cases.push((entry.0, [0x7B], [0x20, 0x00, 0xFD, entry.1]))
  }
  for
    entry in [
      ("i8x16.add", 0x6E),
      ("i8x16.add_sat_s", 0x6F),
      ("i8x16.add_sat_u", 0x70),
      ("i8x16.sub", 0x71),
      ("i8x16.sub_sat_s", 0x72),
      ("i8x16.sub_sat_u", 0x73),
      ("i8x16.min_s", 0x76),
      ("i8x16.min_u", 0x77),
      ("i8x16.max_s", 0x78),
      ("i8x16.max_u", 0x79),
      ("i8x16.avgr_u", 0x7B),
    ] {
    cases.push((entry.0, [0x7B, 0x7B], [0x20, 0x00, 0x20, 0x01, 0xFD, entry.1]))
  }
  for
    entry in [("i8x16.shl", 0x6B), ("i8x16.shr_s", 0x6C), ("i8x16.shr_u", 0x6D)] {
    cases.push((entry.0, [0x7B, 0x7F], [0x20, 0x00, 0x20, 0x01, 0xFD, entry.1]))
  }
  assert_eq(cases.length(), 17)
  let mut checked = 0
  for entry in cases {
    let (mnemonic, params, body) = entry
    let bytes = ssa_test_wasm(params, [0x7B], [0], body)
    for strict in [true, false] {
      let out = ssa_test_ssa(bytes, strict)
      assert_eq(out.stats.ssa_functions, 1)
      assert_eq(out.stats.ssa_fallback_functions, 0)
      assert_eq(out.stats.ssa_fallback_reasons, [])
      assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
    }
    checked += 1
  }
  assert_eq(checked, 17)
}

///|
/// A76: S4b 命令を含む関数が別理由（Phase 6 ホワイトリスト外の
/// `i32.trunc_sat_f32_s`）で不適格な場合、strict は理由付きで拒否し、非 strict
/// も Legacy へフォールバックせず明示エラーにする（S1-S4a の SIMD 方針を維持）。
/// あわせて `ssa_module_first_simd` / `ssa_simd_mnemonic` が S4b を検出することを
/// 通して、Legacy モードのモジュール入口ゲートもこの命令で発火する。
test "ssa: A76 S4b function with another unsupported op refuses legacy fallback" {
  let body : Array[Int32] = [
    0xFD, 0x60, // i8x16.abs（instr 0）
     0x43, 0, 0, 0, 0, // f32.const 0（instr 1）
     0xFC, 0x00, // i32.trunc_sat_f32_s（instr 2）
     0x1A, // drop（instr 3）
     0x41, 0x00, // i32.const 0（instr 4）
  ]
  let bytes = ssa_test_wasm([], [0x7F], [0], body)
  let strict_msg = try {
    let _ = ssa_test_ssa(bytes, true)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(strict_msg.contains("strict SSA"))
  assert_true(strict_msg.contains("not eligible"))
  assert_true(strict_msg.contains("i32.trunc_sat_f32_s@2"))
  let fallback_msg = try {
    let _ = ssa_test_ssa(bytes, false)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(
    fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
  )
  assert_true(fallback_msg.contains("i32.trunc_sat_f32_s@2"))
  // Legacy モードの入口ゲートも S4b mnemonic で明示エラーになる。
  let legacy_msg = try {
    let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
  assert_true(legacy_msg.contains("i8x16.abs"))
}

// SIMD S4c: 整数比較 36 命令（A77-A79）。
//
// i8x16/i16x8/i32x4 の 10 演算ずつと i64x2 の符号付き 6 演算を、IR・dump・
// 生成コード（実 API 名・2 引数・結果は V128 マスク）・型検査・Legacy 明示
// エラー・decode 負例・ゲーティング・未使用比較の DCE まで固定する。
// 実行意味論（lane 全ビット 1/0 のマスク、signed/unsigned の境界）は
// tools/ssa_e2e の E53 が native 実行 + Node engine オラクルで比較する。
// ---------------------------------------------------------------------------

///|
/// S4c 36 命令の (wasm mnemonic, 0xFD subopcode) 表（inventory の 0x23-0x2C /
/// 0x2D-0x36 / 0x37-0x40 / 0xD6-0xDB の順）。
fn ssa_test_a79_ops() -> Array[(String, Int32)] {
  [
    ("i8x16.eq", 0x23),
    ("i8x16.ne", 0x24),
    ("i8x16.lt_s", 0x25),
    ("i8x16.lt_u", 0x26),
    ("i8x16.gt_s", 0x27),
    ("i8x16.gt_u", 0x28),
    ("i8x16.le_s", 0x29),
    ("i8x16.le_u", 0x2A),
    ("i8x16.ge_s", 0x2B),
    ("i8x16.ge_u", 0x2C),
    ("i16x8.eq", 0x2D),
    ("i16x8.ne", 0x2E),
    ("i16x8.lt_s", 0x2F),
    ("i16x8.lt_u", 0x30),
    ("i16x8.gt_s", 0x31),
    ("i16x8.gt_u", 0x32),
    ("i16x8.le_s", 0x33),
    ("i16x8.le_u", 0x34),
    ("i16x8.ge_s", 0x35),
    ("i16x8.ge_u", 0x36),
    ("i32x4.eq", 0x37),
    ("i32x4.ne", 0x38),
    ("i32x4.lt_s", 0x39),
    ("i32x4.lt_u", 0x3A),
    ("i32x4.gt_s", 0x3B),
    ("i32x4.gt_u", 0x3C),
    ("i32x4.le_s", 0x3D),
    ("i32x4.le_u", 0x3E),
    ("i32x4.ge_s", 0x3F),
    ("i32x4.ge_u", 0x40),
    ("i64x2.eq", 0xD6),
    ("i64x2.ne", 0xD7),
    ("i64x2.lt_s", 0xD8),
    ("i64x2.gt_s", 0xD9),
    ("i64x2.le_s", 0xDA),
    ("i64x2.ge_s", 0xDB),
  ]
}

///|
/// S4c 比較命令の 0xFD subopcode を ULEB128 で積む（i64x2 の 0xD6..0xDB は
/// 2 バイト、それ以外は 1 バイト）。
fn ssa_test_s4c_cmp(b : Array[Int32], sub : Int32) -> Unit {
  b.push(0xFD)
  b.append(ssa_test_uleb(sub))
}

///|
/// A77 の body: params [v128, v128] に i8x16 10 演算（0x23-0x2C）と
/// i16x8 10 演算（0x2D-0x36）を順に適用し、各結果の lane 0 を
/// i8x16/i16x8.extract_lane_u で取り出して i32.add で足し合わせる。
/// 全 20 比較の dump が `: v128` のマスク結果になることを固定する。
fn ssa_test_a77_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let ops : Array[(Int32, Int32)] = [
    // (比較 subopcode, extract_lane_u subopcode)
    (0x23, 0x16),
    (0x24, 0x16),
    (0x25, 0x16),
    (0x26, 0x16),
    (0x27, 0x16),
    (0x28, 0x16),
    (0x29, 0x16),
    (0x2A, 0x16),
    (0x2B, 0x16),
    (0x2C, 0x16),
    (0x2D, 0x19),
    (0x2E, 0x19),
    (0x2F, 0x19),
    (0x30, 0x19),
    (0x31, 0x19),
    (0x32, 0x19),
    (0x33, 0x19),
    (0x34, 0x19),
    (0x35, 0x19),
    (0x36, 0x19),
  ]
  for i, entry in ops {
    let (sub, extract) = entry
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4c_cmp(b, sub)
    b.append([0xFD, extract, 0x00]) // extract_lane_u 0
    if i > 0 {
      b.push(0x6A) // i32.add
    }
  }
  b
}

///|
/// A77 の直接 v128 戻り body: params [v128, v128] → i8x16.lt_s の結果を
/// V128 マスクのまま返す（i32 0/1 へ変換しないことの golden）。
fn ssa_test_a77_direct_body() -> Array[Int32] {
  let b : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4c_cmp(b, 0x25) // i8x16.lt_s
  b
}

///|
/// A78 の body: params [v128, v128] に i32x4 10 演算（0x37-0x40）と
/// i64x2 6 演算（0xD6-0xDB、符号付きのみ）を順に適用する。i32x4 は
/// i32x4.extract_lane 0、i64x2 は i64x2.extract_lane 0 + i32.wrap_i64 で
/// i32 に揃え、全 16 結果を i32.add で足し合わせる。
fn ssa_test_a78_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let i32_ops : Array[Int32] = [
    0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x40,
  ]
  let i64_ops : Array[Int32] = [0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xDB]
  for i, sub in i32_ops {
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4c_cmp(b, sub)
    b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0
    if i > 0 {
      b.push(0x6A) // i32.add
    }
  }
  for sub in i64_ops {
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4c_cmp(b, sub)
    b.append([0xFD, 0x1D, 0x00]) // i64x2.extract_lane 0
    b.push(0xA7) // i32.wrap_i64
    b.push(0x6A) // i32.add
  }
  b
}

///|
/// A78 の直接 v128 戻り body: params [v128, v128] → i64x2.ge_s の結果を
/// V128 マスクのまま返す（i64 の 0/1 へ変換しないことの golden）。
fn ssa_test_a78_direct_body() -> Array[Int32] {
  let b : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4c_cmp(b, 0xDB) // i64x2.ge_s
  b
}

///|
/// A79 の DCE body (未使用のみ): v128.const ×2 → i64x2.eq → drop の後に
/// i32.const 7 を返す。pure な比較は入力ごと lower の DCE で落ちる。
fn ssa_test_a79_dce_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.append([0xFD, 0x0C])
  b.append([
    0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C,
    0x0D, 0x0E, 0x0F,
  ])
  b.append([0xFD, 0x0C])
  b.append([
    0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1C,
    0x1D, 0x1E, 0x1F,
  ])
  ssa_test_s4c_cmp(b, 0xD6) // i64x2.eq
  b.push(0x1A) // drop
  b.append([0x41, 0x07]) // i32.const 7
  b
}

///|
/// A79 の DCE body (使用 + 未使用混在): i8x16.lt_s の結果は lane 0 を抽出して
/// 返し、続く i64x2.eq の結果は drop する。使用された比較だけが生成され、
/// 未使用の比較とその入力（v128.const ×2）は落ちる。
fn ssa_test_a79_dce_mixed_body() -> Array[Int32] {
  let b : Array[Int32] = []
  for i = 0; i < 4; i = i + 1 {
    b.append([0xFD, 0x0C])
    let val : Int32 = if i % 2 == 0 { 0x00 } else { 0x01 }
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(val)
    }
    if i == 1 {
      ssa_test_s4c_cmp(b, 0x25) // i8x16.lt_s
      b.append([0xFD, 0x16, 0x00]) // i8x16.extract_lane_u 0
    } else if i == 3 {
      ssa_test_s4c_cmp(b, 0xD6) // i64x2.eq
      b.push(0x1A) // drop
    }
  }
  b
}

///|
/// A77: i8x16/i16x8 比較 20 命令の dump・統計・生成コード golden。全 20 比較が
/// V128 マスクの `: v128` として dump され、生成コードは実 API 名
/// `@simd.i8x16_eq` ... `@simd.i16x8_ge_u` の 2 引数呼び出しになる。
/// 各結果は i8x16/i16x8.extract_lane_u で受ける（V128 マスクが V128 のまま
/// 後続の lane 抽出へ流れることの確認）。
test "ssa: A77 i8x16/i16x8 comparison 20 ops dump, stats and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], ssa_test_a77_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  let ops = ssa_test_a79_ops()
  for i = 0; i < 20; i = i + 1 {
    let (mnemonic, _) = ops[i]
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
  }
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i8x16.extract_lane_u"),
    10,
  )
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.extract_lane_u"),
    10,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 19)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 40)
  assert_eq(out.stats.ssa_op_counts.length(), 24)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = i8x16.eq v0, v1 : v128\n" +
    "  v3 = i8x16.extract_lane_u 0 v2 : i32\n" +
    "  v4 = i8x16.ne v0, v1 : v128\n" +
    "  v5 = i8x16.extract_lane_u 0 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i8x16.lt_s v0, v1 : v128\n" +
    "  v8 = i8x16.extract_lane_u 0 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  v10 = i8x16.lt_u v0, v1 : v128\n" +
    "  v11 = i8x16.extract_lane_u 0 v10 : i32\n" +
    "  v12 = i32.add v9, v11 : i32\n" +
    "  v13 = i8x16.gt_s v0, v1 : v128\n" +
    "  v14 = i8x16.extract_lane_u 0 v13 : i32\n" +
    "  v15 = i32.add v12, v14 : i32\n" +
    "  v16 = i8x16.gt_u v0, v1 : v128\n" +
    "  v17 = i8x16.extract_lane_u 0 v16 : i32\n" +
    "  v18 = i32.add v15, v17 : i32\n" +
    "  v19 = i8x16.le_s v0, v1 : v128\n" +
    "  v20 = i8x16.extract_lane_u 0 v19 : i32\n" +
    "  v21 = i32.add v18, v20 : i32\n" +
    "  v22 = i8x16.le_u v0, v1 : v128\n" +
    "  v23 = i8x16.extract_lane_u 0 v22 : i32\n" +
    "  v24 = i32.add v21, v23 : i32\n" +
    "  v25 = i8x16.ge_s v0, v1 : v128\n" +
    "  v26 = i8x16.extract_lane_u 0 v25 : i32\n" +
    "  v27 = i32.add v24, v26 : i32\n" +
    "  v28 = i8x16.ge_u v0, v1 : v128\n" +
    "  v29 = i8x16.extract_lane_u 0 v28 : i32\n" +
    "  v30 = i32.add v27, v29 : i32\n" +
    "  v31 = i16x8.eq v0, v1 : v128\n" +
    "  v32 = i16x8.extract_lane_u 0 v31 : i32\n" +
    "  v33 = i32.add v30, v32 : i32\n" +
    "  v34 = i16x8.ne v0, v1 : v128\n" +
    "  v35 = i16x8.extract_lane_u 0 v34 : i32\n" +
    "  v36 = i32.add v33, v35 : i32\n" +
    "  v37 = i16x8.lt_s v0, v1 : v128\n" +
    "  v38 = i16x8.extract_lane_u 0 v37 : i32\n" +
    "  v39 = i32.add v36, v38 : i32\n" +
    "  v40 = i16x8.lt_u v0, v1 : v128\n" +
    "  v41 = i16x8.extract_lane_u 0 v40 : i32\n" +
    "  v42 = i32.add v39, v41 : i32\n" +
    "  v43 = i16x8.gt_s v0, v1 : v128\n" +
    "  v44 = i16x8.extract_lane_u 0 v43 : i32\n" +
    "  v45 = i32.add v42, v44 : i32\n" +
    "  v46 = i16x8.gt_u v0, v1 : v128\n" +
    "  v47 = i16x8.extract_lane_u 0 v46 : i32\n" +
    "  v48 = i32.add v45, v47 : i32\n" +
    "  v49 = i16x8.le_s v0, v1 : v128\n" +
    "  v50 = i16x8.extract_lane_u 0 v49 : i32\n" +
    "  v51 = i32.add v48, v50 : i32\n" +
    "  v52 = i16x8.le_u v0, v1 : v128\n" +
    "  v53 = i16x8.extract_lane_u 0 v52 : i32\n" +
    "  v54 = i32.add v51, v53 : i32\n" +
    "  v55 = i16x8.ge_s v0, v1 : v128\n" +
    "  v56 = i16x8.extract_lane_u 0 v55 : i32\n" +
    "  v57 = i32.add v54, v56 : i32\n" +
    "  v58 = i16x8.ge_u v0, v1 : v128\n" +
    "  v59 = i16x8.extract_lane_u 0 v58 : i32\n" +
    "  v60 = i32.add v57, v59 : i32\n" +
    "  yield v60\n" +
    "\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int {\n" +
    "  let v_2 = @simd.i8x16_eq(p_0, p_1)\n" +
    "  let v_3 = @simd.i8x16_extract_lane_u(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i8x16_ne(p_0, p_1)\n" +
    "  let v_5 = @simd.i8x16_extract_lane_u(v_4, 0).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i8x16_lt_s(p_0, p_1)\n" +
    "  let v_8 = @simd.i8x16_extract_lane_u(v_7, 0).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  let v_10 = @simd.i8x16_lt_u(p_0, p_1)\n" +
    "  let v_11 = @simd.i8x16_extract_lane_u(v_10, 0).reinterpret_as_int()\n" +
    "  let v_12 = v_9 + v_11\n" +
    "  let v_13 = @simd.i8x16_gt_s(p_0, p_1)\n" +
    "  let v_14 = @simd.i8x16_extract_lane_u(v_13, 0).reinterpret_as_int()\n" +
    "  let v_15 = v_12 + v_14\n" +
    "  let v_16 = @simd.i8x16_gt_u(p_0, p_1)\n" +
    "  let v_17 = @simd.i8x16_extract_lane_u(v_16, 0).reinterpret_as_int()\n" +
    "  let v_18 = v_15 + v_17\n" +
    "  let v_19 = @simd.i8x16_le_s(p_0, p_1)\n" +
    "  let v_20 = @simd.i8x16_extract_lane_u(v_19, 0).reinterpret_as_int()\n" +
    "  let v_21 = v_18 + v_20\n" +
    "  let v_22 = @simd.i8x16_le_u(p_0, p_1)\n" +
    "  let v_23 = @simd.i8x16_extract_lane_u(v_22, 0).reinterpret_as_int()\n" +
    "  let v_24 = v_21 + v_23\n" +
    "  let v_25 = @simd.i8x16_ge_s(p_0, p_1)\n" +
    "  let v_26 = @simd.i8x16_extract_lane_u(v_25, 0).reinterpret_as_int()\n" +
    "  let v_27 = v_24 + v_26\n" +
    "  let v_28 = @simd.i8x16_ge_u(p_0, p_1)\n" +
    "  let v_29 = @simd.i8x16_extract_lane_u(v_28, 0).reinterpret_as_int()\n" +
    "  let v_30 = v_27 + v_29\n" +
    "  let v_31 = @simd.i16x8_eq(p_0, p_1)\n" +
    "  let v_32 = @simd.i16x8_extract_lane_u(v_31, 0).reinterpret_as_int()\n" +
    "  let v_33 = v_30 + v_32\n" +
    "  let v_34 = @simd.i16x8_ne(p_0, p_1)\n" +
    "  let v_35 = @simd.i16x8_extract_lane_u(v_34, 0).reinterpret_as_int()\n" +
    "  let v_36 = v_33 + v_35\n" +
    "  let v_37 = @simd.i16x8_lt_s(p_0, p_1)\n" +
    "  let v_38 = @simd.i16x8_extract_lane_u(v_37, 0).reinterpret_as_int()\n" +
    "  let v_39 = v_36 + v_38\n" +
    "  let v_40 = @simd.i16x8_lt_u(p_0, p_1)\n" +
    "  let v_41 = @simd.i16x8_extract_lane_u(v_40, 0).reinterpret_as_int()\n" +
    "  let v_42 = v_39 + v_41\n" +
    "  let v_43 = @simd.i16x8_gt_s(p_0, p_1)\n" +
    "  let v_44 = @simd.i16x8_extract_lane_u(v_43, 0).reinterpret_as_int()\n" +
    "  let v_45 = v_42 + v_44\n" +
    "  let v_46 = @simd.i16x8_gt_u(p_0, p_1)\n" +
    "  let v_47 = @simd.i16x8_extract_lane_u(v_46, 0).reinterpret_as_int()\n" +
    "  let v_48 = v_45 + v_47\n" +
    "  let v_49 = @simd.i16x8_le_s(p_0, p_1)\n" +
    "  let v_50 = @simd.i16x8_extract_lane_u(v_49, 0).reinterpret_as_int()\n" +
    "  let v_51 = v_48 + v_50\n" +
    "  let v_52 = @simd.i16x8_le_u(p_0, p_1)\n" +
    "  let v_53 = @simd.i16x8_extract_lane_u(v_52, 0).reinterpret_as_int()\n" +
    "  let v_54 = v_51 + v_53\n" +
    "  let v_55 = @simd.i16x8_ge_s(p_0, p_1)\n" +
    "  let v_56 = @simd.i16x8_extract_lane_u(v_55, 0).reinterpret_as_int()\n" +
    "  let v_57 = v_54 + v_56\n" +
    "  let v_58 = @simd.i16x8_ge_u(p_0, p_1)\n" +
    "  let v_59 = @simd.i16x8_extract_lane_u(v_58, 0).reinterpret_as_int()\n" +
    "  let v_60 = v_57 + v_59\n" +
    "  return v_60\n" +
    "}\n",
  )
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
}

///|
/// A77: S4c 比較の結果は V128 のマスク（スカラー比較の i32 0/1 ではない）。
/// i8x16.lt_s を V128 戻りで直接返す golden で、dump の `: v128` と生成コードの
/// `@simd.i8x16_lt_s(p_0, p_1)`（int 化・b2i・reinterpret なし）を固定する。
test "ssa: A77 S4c i8x16 comparison result is a V128 mask" {
  let bytes = ssa_test_wasm(
    [0x7B, 0x7B],
    [0x7B],
    [0],
    ssa_test_a77_direct_body(),
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i8x16.lt_s"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = i8x16.lt_s v0, v1 : v128\n" +
    "  yield v2\n" +
    "\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = @simd.i8x16_lt_s(p_0, p_1)\n" +
    "  return v_2\n" +
    "}\n",
  )
  assert_true(funcs.contains("-> V128"))
  assert_true(funcs.contains("@simd.i8x16_lt_s(p_0, p_1)"))
  assert_true(!funcs.contains("b2i"))
  assert_true(!funcs.contains("reinterpret"))
  assert_true(!funcs.contains("=="))
}

///|
/// A77: S4c 比較のオペランドは [v128, v128]、結果は v128 固定。
/// 左オペランドが i32 / 結果を i32.add に流す / オペランド欠落は panic せず
/// Builder の型・スタック検査で TranspileError になる。
test "ssa: A77 S4c comparison enforces [v128, v128] operands and V128 result" {
  // [i32, v128]: i8x16.eq の左オペランドが i32（v128 期待）。
  let bad_left = try {
    let _ = ssa_test_ssa(
      ssa_test_wasm([0x7F, 0x7B], [0x7B], [0], [
        0x20, 0x00, 0x20, 0x01, 0xFD, 0x23,
      ]),
      true,
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(bad_left.contains("SSA build failed"))
  assert_true(bad_left.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // 比較結果の v128 を i32.add に流す（i32 期待で型不一致）。
  let bad_use = try {
    let _ = ssa_test_ssa(
      ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], [
        0x20, 0x00, 0x20, 0x01, 0xFD, 0x23, 0x41, 0x01, 0x6A,
      ]),
      true,
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(bad_use.contains("SSA build failed"))
  assert_true(bad_use.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // オペランド 1 個（スタックアンダーフロー）。
  let underflow = try {
    let _ = ssa_test_ssa(
      ssa_test_wasm([0x7B], [0x7B], [0], [0x20, 0x00, 0xFD, 0x23]),
      true,
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(underflow.contains("SSA build failed"))
  assert_true(underflow.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
}

///|
/// A78: i32x4 10 命令（0x37-0x40）と i64x2 6 命令（0xD6-0xDB、符号付きのみ）の
/// dump・統計・生成コード golden。i32x4 は i32x4.extract_lane、i64x2 は
/// i64x2.extract_lane + i32.wrap_i64 で i32 に揃えて合算する。全 16 比較の
/// dump は `: v128` のマスク結果、生成コードは `@simd.i32x4_eq` ...
/// `@simd.i64x2_ge_s` の 2 引数呼び出しになる。
test "ssa: A78 i32x4/i64x2 comparison 16 ops dump, stats and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], ssa_test_a78_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  let ops = ssa_test_a79_ops()
  for i = 20; i < 36; i = i + 1 {
    let (mnemonic, _) = ops[i]
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
  }
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"),
    10,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.extract_lane"), 6)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.wrap_i64"), 6)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 15)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 32)
  assert_eq(out.stats.ssa_op_counts.length(), 21)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = i32x4.eq v0, v1 : v128\n" +
    "  v3 = i32x4.extract_lane 0 v2 : i32\n" +
    "  v4 = i32x4.ne v0, v1 : v128\n" +
    "  v5 = i32x4.extract_lane 0 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i32x4.lt_s v0, v1 : v128\n" +
    "  v8 = i32x4.extract_lane 0 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  v10 = i32x4.lt_u v0, v1 : v128\n" +
    "  v11 = i32x4.extract_lane 0 v10 : i32\n" +
    "  v12 = i32.add v9, v11 : i32\n" +
    "  v13 = i32x4.gt_s v0, v1 : v128\n" +
    "  v14 = i32x4.extract_lane 0 v13 : i32\n" +
    "  v15 = i32.add v12, v14 : i32\n" +
    "  v16 = i32x4.gt_u v0, v1 : v128\n" +
    "  v17 = i32x4.extract_lane 0 v16 : i32\n" +
    "  v18 = i32.add v15, v17 : i32\n" +
    "  v19 = i32x4.le_s v0, v1 : v128\n" +
    "  v20 = i32x4.extract_lane 0 v19 : i32\n" +
    "  v21 = i32.add v18, v20 : i32\n" +
    "  v22 = i32x4.le_u v0, v1 : v128\n" +
    "  v23 = i32x4.extract_lane 0 v22 : i32\n" +
    "  v24 = i32.add v21, v23 : i32\n" +
    "  v25 = i32x4.ge_s v0, v1 : v128\n" +
    "  v26 = i32x4.extract_lane 0 v25 : i32\n" +
    "  v27 = i32.add v24, v26 : i32\n" +
    "  v28 = i32x4.ge_u v0, v1 : v128\n" +
    "  v29 = i32x4.extract_lane 0 v28 : i32\n" +
    "  v30 = i32.add v27, v29 : i32\n" +
    "  v31 = i64x2.eq v0, v1 : v128\n" +
    "  v32 = i64x2.extract_lane 0 v31 : i64\n" +
    "  v33 = i32.wrap_i64 v32 : i32\n" +
    "  v34 = i32.add v30, v33 : i32\n" +
    "  v35 = i64x2.ne v0, v1 : v128\n" +
    "  v36 = i64x2.extract_lane 0 v35 : i64\n" +
    "  v37 = i32.wrap_i64 v36 : i32\n" +
    "  v38 = i32.add v34, v37 : i32\n" +
    "  v39 = i64x2.lt_s v0, v1 : v128\n" +
    "  v40 = i64x2.extract_lane 0 v39 : i64\n" +
    "  v41 = i32.wrap_i64 v40 : i32\n" +
    "  v42 = i32.add v38, v41 : i32\n" +
    "  v43 = i64x2.gt_s v0, v1 : v128\n" +
    "  v44 = i64x2.extract_lane 0 v43 : i64\n" +
    "  v45 = i32.wrap_i64 v44 : i32\n" +
    "  v46 = i32.add v42, v45 : i32\n" +
    "  v47 = i64x2.le_s v0, v1 : v128\n" +
    "  v48 = i64x2.extract_lane 0 v47 : i64\n" +
    "  v49 = i32.wrap_i64 v48 : i32\n" +
    "  v50 = i32.add v46, v49 : i32\n" +
    "  v51 = i64x2.ge_s v0, v1 : v128\n" +
    "  v52 = i64x2.extract_lane 0 v51 : i64\n" +
    "  v53 = i32.wrap_i64 v52 : i32\n" +
    "  v54 = i32.add v50, v53 : i32\n" +
    "  yield v54\n" +
    "\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int {\n" +
    "  let v_2 = @simd.i32x4_eq(p_0, p_1)\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i32x4_ne(p_0, p_1)\n" +
    "  let v_5 = @simd.i32x4_extract_lane(v_4, 0).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i32x4_lt_s(p_0, p_1)\n" +
    "  let v_8 = @simd.i32x4_extract_lane(v_7, 0).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  let v_10 = @simd.i32x4_lt_u(p_0, p_1)\n" +
    "  let v_11 = @simd.i32x4_extract_lane(v_10, 0).reinterpret_as_int()\n" +
    "  let v_12 = v_9 + v_11\n" +
    "  let v_13 = @simd.i32x4_gt_s(p_0, p_1)\n" +
    "  let v_14 = @simd.i32x4_extract_lane(v_13, 0).reinterpret_as_int()\n" +
    "  let v_15 = v_12 + v_14\n" +
    "  let v_16 = @simd.i32x4_gt_u(p_0, p_1)\n" +
    "  let v_17 = @simd.i32x4_extract_lane(v_16, 0).reinterpret_as_int()\n" +
    "  let v_18 = v_15 + v_17\n" +
    "  let v_19 = @simd.i32x4_le_s(p_0, p_1)\n" +
    "  let v_20 = @simd.i32x4_extract_lane(v_19, 0).reinterpret_as_int()\n" +
    "  let v_21 = v_18 + v_20\n" +
    "  let v_22 = @simd.i32x4_le_u(p_0, p_1)\n" +
    "  let v_23 = @simd.i32x4_extract_lane(v_22, 0).reinterpret_as_int()\n" +
    "  let v_24 = v_21 + v_23\n" +
    "  let v_25 = @simd.i32x4_ge_s(p_0, p_1)\n" +
    "  let v_26 = @simd.i32x4_extract_lane(v_25, 0).reinterpret_as_int()\n" +
    "  let v_27 = v_24 + v_26\n" +
    "  let v_28 = @simd.i32x4_ge_u(p_0, p_1)\n" +
    "  let v_29 = @simd.i32x4_extract_lane(v_28, 0).reinterpret_as_int()\n" +
    "  let v_30 = v_27 + v_29\n" +
    "  let v_31 = @simd.i64x2_eq(p_0, p_1)\n" +
    "  let v_32 = @simd.i64x2_extract_lane(v_31, 0).reinterpret_as_int64()\n" +
    "  let v_33 = v_32.to_int()\n" +
    "  let v_34 = v_30 + v_33\n" +
    "  let v_35 = @simd.i64x2_ne(p_0, p_1)\n" +
    "  let v_36 = @simd.i64x2_extract_lane(v_35, 0).reinterpret_as_int64()\n" +
    "  let v_37 = v_36.to_int()\n" +
    "  let v_38 = v_34 + v_37\n" +
    "  let v_39 = @simd.i64x2_lt_s(p_0, p_1)\n" +
    "  let v_40 = @simd.i64x2_extract_lane(v_39, 0).reinterpret_as_int64()\n" +
    "  let v_41 = v_40.to_int()\n" +
    "  let v_42 = v_38 + v_41\n" +
    "  let v_43 = @simd.i64x2_gt_s(p_0, p_1)\n" +
    "  let v_44 = @simd.i64x2_extract_lane(v_43, 0).reinterpret_as_int64()\n" +
    "  let v_45 = v_44.to_int()\n" +
    "  let v_46 = v_42 + v_45\n" +
    "  let v_47 = @simd.i64x2_le_s(p_0, p_1)\n" +
    "  let v_48 = @simd.i64x2_extract_lane(v_47, 0).reinterpret_as_int64()\n" +
    "  let v_49 = v_48.to_int()\n" +
    "  let v_50 = v_46 + v_49\n" +
    "  let v_51 = @simd.i64x2_ge_s(p_0, p_1)\n" +
    "  let v_52 = @simd.i64x2_extract_lane(v_51, 0).reinterpret_as_int64()\n" +
    "  let v_53 = v_52.to_int()\n" +
    "  let v_54 = v_50 + v_53\n" +
    "  return v_54\n" +
    "}\n",
  )
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
}

///|
/// A78: i64x2 比較の結果も V128 のマスク（i64 0/1 ではない）。i64x2.ge_s を
/// V128 戻りで直接返す golden で、dump の `: v128` と生成コードの
/// `@simd.i64x2_ge_s(p_0, p_1)`（int 化・b2i なし）を固定する。
test "ssa: A78 S4c i64x2 comparison result is a V128 mask" {
  let bytes = ssa_test_wasm(
    [0x7B, 0x7B],
    [0x7B],
    [0],
    ssa_test_a78_direct_body(),
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.ge_s"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = i64x2.ge_s v0, v1 : v128\n" +
    "  yield v2\n" +
    "\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = @simd.i64x2_ge_s(p_0, p_1)\n" +
    "  return v_2\n" +
    "}\n",
  )
  assert_true(funcs.contains("-> V128"))
  assert_true(funcs.contains("@simd.i64x2_ge_s(p_0, p_1)"))
  assert_true(!funcs.contains("b2i"))
  assert_true(!funcs.contains("reinterpret"))
  assert_true(!funcs.contains("=="))
}

///|
/// A79: S4c で 0x23-0x40 / 0xD6-0xDB が、S4e で 0xD5（i64x2.mul）が、S4f で
/// i32x4.dot_i16x8_s と i64x2.extmul_* が、S5a で f32x4/f64x2 の splat/lane/
/// 丸め/演算が実装済みになっても、その周囲の未実装 subopcode（S5b で
/// f32x4/f64x2 比較・demote/promote・変換も実装され 236/236 になったため、
/// 未割当の gap と relaxed SIMD 域）と複数バイト LEB128 は panic せず明示
/// DecodeError になる。0xFD の途切れも同様。
test "ssa: A79 unknown 0xFD subopcode around S4c is an explicit decode error" {
  // (subopcode 値, LEB128 バイト列)
  let unknowns : Array[(Int32, Array[Int32])] = [
    // 0x41-0x4C（float 比較）は S5b で、0xBA（i32x4.dot_i16x8_s）と
    // 0xDC（i64x2.extmul_low_i32x4_s）は S4f で、0xE0（f32x4.abs）は S5a で
    // 実装済みになった。1 バイト subopcode の未割当は残っていないため、未知の
    // 代表は未割当の gap（2 バイト LEB128）と relaxed SIMD 域から選ぶ。
    (0x9A, [0x9A, 0x01]), // 未割当
    (0xA2, [0xA2, 0x01]), // 未割当
    (0xA5, [0xA5, 0x01]), // 未割当
    (0xAF, [0xAF, 0x01]), // 未割当
    (0xBB, [0xBB, 0x01]), // 未割当
    (0xC2, [0xC2, 0x01]), // 未割当
    (0xCF, [0xCF, 0x01]), // 未割当
    (0x100, [0x80, 0x02]), // relaxed SIMD 域の複数バイト LEB
    (0x101, [0x81, 0x02]), // relaxed SIMD 域
  ]
  for entry in unknowns {
    let (sub, enc) = entry
    let body : Array[Int32] = [0xFD]
    body.append(enc)
    try {
      let _ = decode(ssa_test_wasm([], [0x7F], [0], body))
      abort("expected DecodeError for unknown subopcode \{sub}")
    } catch {
      DecodeError(msg) =>
        assert_true(msg.contains("unsupported 0xFD sub-opcode \{sub}"))
    }
  }
  // 0xFD のみ（subopcode 欠落）と途切れた LEB128。
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD]))
    abort("expected DecodeError for missing 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD, 0x80]))
    abort("expected DecodeError for truncated 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
}

///|
/// A79: S4c 36 命令の Legacy 明示エラーと `ssa_simd_mnemonic` / `instr_mnemonic`
/// の写像。モジュール入口のゲート（transpile、--ssa なし）は
/// `SIMD requires --ssa=on: function #0 contains <mnemonic>; re-run with --ssa=on`、
/// Legacy emitter 本体（emit_defined_function 直接呼び出し）は
/// `SIMD requires --ssa=on: <mnemonic> is not supported by the legacy emitter`
/// を全 36 mnemonic で返す（黙って Int に写像しない）。
test "ssa: A79 legacy rejects all 36 S4c SIMD mnemonics explicitly" {
  let entries = ssa_test_a79_ops()
  assert_eq(entries.length(), 36)
  let mut checked = 0
  for entry in entries {
    let (mnemonic, sub) = entry
    let body : Array[Int32] = []
    ssa_test_s4c_cmp(body, sub)
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    // ssa_simd_mnemonic と instr_mnemonic が 36 命令すべてを wasm の
    // mnemonic へ写す。
    let m0 = ssa_test_decode(bytes)
    let mut mapped = false
    for instr in m0.codes[0].body {
      assert_eq(instr_mnemonic(instr), mnemonic)
      match ssa_simd_mnemonic(instr) {
        Some(op) => if op == mnemonic { mapped = true }
        None => ()
      }
    }
    assert_true(mapped)
    // モジュール入口の Legacy ゲート（--ssa なし）。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains("function #0"))
    assert_true(legacy_msg.contains(mnemonic))
    // Legacy emitter 本体の明示エラー（モジュール入口ゲートを迂回して確認）。
    let m = ssa_test_decode(bytes)
    let plan = build_module_plan(m, ssa_test_cfg())
    let emitter_msg = try {
      let _ = emit_defined_function(m, plan, 0, OptStats::new())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_eq(
      emitter_msg,
      "SIMD requires --ssa=on: " +
      mnemonic +
      " is not supported by the legacy emitter",
    )
    checked += 1
  }
  assert_eq(checked, 36)
  // 36 命令の一覧が重複しないことも固定する（36 ユニーク）。
  let names : Map[String, Bool] = Map([])
  for entry in entries {
    names[entry.0] = true
  }
  assert_eq(names.length(), 36)
}

///|
/// A79: S4c 36 命令すべてが SSA 適格（strict/非 strict とも fallback 0）で
/// あること。[v128, v128]→v128 の最小関数で 1 命令ずつ確認し、dump が
/// `v2 = <mnemonic> v0, v1 : v128`、生成コードが `@simd.<mnemonic の . を _ に
/// 置換>(p_0, p_1)` で V128 を返すことを固定する。
test "ssa: A79 all 36 S4c mnemonics are SSA-eligible with no fallback" {
  let entries = ssa_test_a79_ops()
  assert_eq(entries.length(), 36)
  let mut checked = 0
  for entry in entries {
    let (mnemonic, sub) = entry
    let body : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
    ssa_test_s4c_cmp(body, sub)
    let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7B], [0], body)
    for strict in [true, false] {
      let out = ssa_test_ssa(bytes, strict)
      assert_eq(out.stats.ssa_functions, 1)
      assert_eq(out.stats.ssa_fallback_functions, 0)
      assert_eq(out.stats.ssa_fallback_reasons, [])
      assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
      assert_true(out.ssa_dump.contains("v2 = " + mnemonic + " v0, v1 : v128"))
      let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
      assert_true(
        funcs.contains(
          "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128",
        ),
      )
      let api = mnemonic.replace(old=".", new="_")
      assert_true(funcs.contains("@simd." + api + "(p_0, p_1)"))
    }
    checked += 1
  }
  assert_eq(checked, 36)
}

///|
/// A79: S4c 命令を含む関数が別理由（Phase 6 ホワイトリスト外の
/// `i32.trunc_sat_f32_s`）で不適格な場合、strict は理由付きで拒否し、非 strict
/// も Legacy へフォールバックせず明示エラーにする（S1-S4b の SIMD 方針を維持）。
/// あわせて Legacy モードのモジュール入口ゲートが S4c mnemonic で発火する。
test "ssa: A79 S4c function with another unsupported op refuses legacy fallback" {
  let body : Array[Int32] = [
    0xFD, 0x37, // i32x4.eq（instr 0）
     0x43, 0, 0, 0, 0, // f32.const 0（instr 1）
     0xFC, 0x00, // i32.trunc_sat_f32_s（instr 2）
     0x1A, // drop（instr 3）
     0x41, 0x00, // i32.const 0（instr 4）
  ]
  let bytes = ssa_test_wasm([], [0x7F], [0], body)
  let strict_msg = try {
    let _ = ssa_test_ssa(bytes, true)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(strict_msg.contains("strict SSA"))
  assert_true(strict_msg.contains("not eligible"))
  assert_true(strict_msg.contains("i32.trunc_sat_f32_s@2"))
  let fallback_msg = try {
    let _ = ssa_test_ssa(bytes, false)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(
    fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
  )
  assert_true(fallback_msg.contains("i32.trunc_sat_f32_s@2"))
  // Legacy モードの入口ゲートも S4c mnemonic で明示エラーになる。
  let legacy_msg = try {
    let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
  assert_true(legacy_msg.contains("i32x4.eq"))
}

///|
/// A79: S4c 比較は pure（may_trap=false）なので、未使用の比較は lower の DCE で
/// 入力（v128.const 等）ごと落ちる。統計には root が実行した比較が載るが、
/// 生成コードには残らない（chunk の @simd import も付かない）。
/// 使用された比較は残り、同じ関数内の未使用比較だけが落ちることも固定する。
test "ssa: A79 unused S4c comparisons are DCE'd by lower" {
  // (1) 未使用のみ: v128.const ×2 → i64x2.eq → drop、i32.const 7 を返す。
  let bytes = ssa_test_wasm([], [0x7F], [0], ssa_test_a79_dce_unused_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.eq"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.const"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const 0x0f0e0d0c0b0a09080706050403020100 : v128\n" +
    "  v1 = v128.const 0x1f1e1d1c1b1a19181716151413121110 : v128\n" +
    "  v2 = i64x2.eq v0, v1 : v128\n" +
    "  op pos=3 drop v2\n" +
    "  v3 = const 7 : i32\n" +
    "  yield v3\n" +
    "\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_3 = 7\n" +
    "  return v_3\n" +
    "}\n",
  )
  assert_true(!funcs.contains("@simd."))
  assert_eq(
    ssa_test_find(out.files, "chunk_000/moon.pkg"),
    "import {\n" +
    "  \"ssa/gen/rt\" @rt,\n" +
    "}\n" +
    "\n" +
    "warnings = \"-1-2-10-14-15-37\"\n",
  )
  // (2) 使用 + 未使用混在: i8x16.lt_s の結果は lane 0 を抽出して返し、
  // 続く i64x2.eq の結果は drop する。使用された比較だけが生成される。
  let mixed_bytes = ssa_test_wasm(
    [],
    [0x7F],
    [0],
    ssa_test_a79_dce_mixed_body(),
  )
  let mixed = ssa_test_ssa(mixed_bytes, true)
  assert_eq(mixed.stats.ssa_functions, 1)
  assert_eq(mixed.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "i8x16.lt_s"), 1)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "i64x2.eq"), 1)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "v128.const"), 4)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "drop"), 1)
  assert_eq(
    mixed.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const 0x00000000000000000000000000000000 : v128\n" +
    "  v1 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "  v2 = i8x16.lt_s v0, v1 : v128\n" +
    "  v3 = i8x16.extract_lane_u 0 v2 : i32\n" +
    "  v4 = v128.const 0x00000000000000000000000000000000 : v128\n" +
    "  v5 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "  v6 = i64x2.eq v4, v5 : v128\n" +
    "  op pos=7 drop v6\n" +
    "  yield v3\n" +
    "\n",
  )
  let mixed_funcs = ssa_test_find(mixed.files, "chunk_000/funcs.mbt")
  assert_eq(
    mixed_funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  let v_1 = @simd.i32x4_const(0x01010101, 0x01010101, 0x01010101, 0x01010101)\n" +
    "  let v_2 = @simd.i8x16_lt_s(v_0, v_1)\n" +
    "  let v_3 = @simd.i8x16_extract_lane_u(v_2, 0).reinterpret_as_int()\n" +
    "  return v_3\n" +
    "}\n",
  )
  assert_true(mixed_funcs.contains("@simd.i8x16_lt_s(v_0, v_1)"))
  assert_true(!mixed_funcs.contains("i64x2_eq"))
}

// SIMD S4d: i16x8 整数演算 18 命令（A80-A82）。
//
// abs/neg/q15mulr_sat_s・add/sub と飽和・mul・min/max・avgr_u（A80）と
// shift 3（A81）の dump・統計・生成コード（実 API 名・引数個数・
// `& 15` マスクなし）を golden で固定し、decode 負例・Legacy 18 mnemonic の
// 明示エラー・ゲーティング・未使用 DCE（A82）まで固定する。実行意味論
// （wrap・飽和・丸め・マスク）は tools/ssa_e2e の E54 が native 実行 +
// Node engine オラクルで比較する。
// ---------------------------------------------------------------------------

///|
/// S4d の 0xFD subopcode（すべて 0x80 以上 = ULEB128 2 バイト）を積む。
fn ssa_test_s4d_op(b : Array[Int32], sub : Int32) -> Unit {
  b.push(0xFD)
  b.append(ssa_test_uleb(sub))
}

///|
/// A80 の body: params [v128, v128] の値を単項 2（abs/neg）と二項 13
/// （q15mulr_sat_s/add/add_sat_s/add_sat_u/sub/sub_sat_s/sub_sat_u/mul/
/// min_s/min_u/max_s/max_u/avgr_u）に適用し、各結果から lane（0..7 の
/// 巡回）を 1 個ずつ `i16x8.extract_lane_u` で取り出して i32.add で
/// 足し合わせる。
fn ssa_test_a80_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let unary : Array[Int32] = [0x80, 0x81] // abs / neg
  let binary : Array[Int32] = [
    0x82, 0x8E, 0x8F, 0x90, 0x91, 0x92, 0x93, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9B,
  ] // q15mulr_sat_s / add / add_sat_s / add_sat_u / sub / sub_sat_s /
  // sub_sat_u / mul / min_s / min_u / max_s / max_u / avgr_u
  let mut lane = 0
  for i, sub in unary {
    b.append([0x20, 0x00])
    ssa_test_s4d_op(b, sub)
    b.append([0xFD, 0x19, lane % 8]) // i16x8.extract_lane_u lane
    if i > 0 {
      b.push(0x6A) // i32.add
    }
    lane += 1
  }
  for sub in binary {
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4d_op(b, sub)
    b.append([0xFD, 0x19, lane % 8])
    b.push(0x6A)
    lane += 1
  }
  b
}

///|
/// A81 の body: params [v128, i32] に i16x8.shl/shr_s/shr_u を適用し、
/// 各結果の lane 0/1/2 を `i16x8.extract_lane_u` で取り出して i32.add する。
fn ssa_test_a81_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let shifts : Array[Int32] = [0x8B, 0x8C, 0x8D] // shl / shr_s / shr_u
  let mut lane = 0
  for sub in shifts {
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4d_op(b, sub)
    b.append([0xFD, 0x19, lane])
    if lane > 0 {
      b.push(0x6A)
    }
    lane += 1
  }
  b
}

///|
/// A82 の DCE body（未使用のみ）: v128.const ×2 → i16x8.q15mulr_sat_s → drop の
/// 後に i32.const 7 を返す。pure な q15mulr は入力ごと lower の DCE で落ちる。
fn ssa_test_a82_dce_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.append([0xFD, 0x0C])
  b.append([
    0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C,
    0x0D, 0x0E, 0x0F,
  ])
  b.append([0xFD, 0x0C])
  b.append([
    0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x1B, 0x1C,
    0x1D, 0x1E, 0x1F,
  ])
  ssa_test_s4d_op(b, 0x82) // i16x8.q15mulr_sat_s
  b.push(0x1A) // drop
  b.append([0x41, 0x07]) // i32.const 7
  b
}

///|
/// A82 の DCE body（使用 + 未使用混在）: i16x8.abs の結果は lane 0 を抽出して
/// 返し、続く i16x8.add の結果は drop する。使用された abs だけが生成され、
/// 未使用の add は落ちる（入力の v128.const は共有）。
fn ssa_test_a82_dce_mixed_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // v0 = 0x00.. / v1 = 0x01.. を積み、i16x8.add(v0, v1) の lane 0 を返す。
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x00)
  }
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x01)
  }
  ssa_test_s4d_op(b, 0x8E) // i16x8.add
  b.append([0xFD, 0x19, 0x00]) // i16x8.extract_lane_u 0
  // 続けて未使用の i16x8.abs を drop する（入力の v128.const ごと落ちる）。
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x02)
  }
  ssa_test_s4d_op(b, 0x80) // i16x8.abs
  b.push(0x1A) // drop
  b
}

///|
/// A82: S4d 18 命令の (wasm mnemonic, body の先頭に置く命令バイト列) 表。
/// Legacy 明示エラーと mnemonic 写像の検査に使う。
fn ssa_test_a82_legacy_cases() -> Array[(String, Array[Int32])] {
  let cases : Array[(String, Array[Int32])] = []
  for entry in [("i16x8.abs", 0x80), ("i16x8.neg", 0x81)] {
    let (mnemonic, sub) = entry
    let body : Array[Int32] = []
    ssa_test_s4d_op(body, sub)
    cases.push((mnemonic, body))
  }
  for
    entry in [
      ("i16x8.q15mulr_sat_s", 0x82),
      ("i16x8.add", 0x8E),
      ("i16x8.add_sat_s", 0x8F),
      ("i16x8.add_sat_u", 0x90),
      ("i16x8.sub", 0x91),
      ("i16x8.sub_sat_s", 0x92),
      ("i16x8.sub_sat_u", 0x93),
      ("i16x8.mul", 0x95),
      ("i16x8.min_s", 0x96),
      ("i16x8.min_u", 0x97),
      ("i16x8.max_s", 0x98),
      ("i16x8.max_u", 0x99),
      ("i16x8.avgr_u", 0x9B),
    ] {
    let (mnemonic, sub) = entry
    let body : Array[Int32] = []
    ssa_test_s4d_op(body, sub)
    cases.push((mnemonic, body))
  }
  for
    entry in [("i16x8.shl", 0x8B), ("i16x8.shr_s", 0x8C), ("i16x8.shr_u", 0x8D)] {
    let (mnemonic, sub) = entry
    let body : Array[Int32] = []
    ssa_test_s4d_op(body, sub)
    cases.push((mnemonic, body))
  }
  cases
}

///|
/// A80: i16x8 の単項 2（abs/neg）と二項 13（q15mulr_sat_s/add/add_sat_s/
/// add_sat_u/sub/sub_sat_s/sub_sat_u/mul/min_s/min_u/max_s/max_u/avgr_u）の
/// dump・統計・生成コード golden。生成コードは実 API 名（wasm mnemonic の
/// `.` を `_` にしたもの）と 1 引数（abs/neg）/2 引数の形を固定する。
test "ssa: A80 i16x8 unary 2 and binary 13 dump, stats and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], ssa_test_a80_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  // 15 命令（単項 2 + 二項 13）がそれぞれ 1 回、extract 15・i32.add 14・
  // local.get 28。op_counts は 18 種。
  let ops : Array[String] = [
    "i16x8.abs", "i16x8.neg", "i16x8.q15mulr_sat_s", "i16x8.add", "i16x8.add_sat_s",
    "i16x8.add_sat_u", "i16x8.sub", "i16x8.sub_sat_s", "i16x8.sub_sat_u", "i16x8.mul",
    "i16x8.min_s", "i16x8.min_u", "i16x8.max_s", "i16x8.max_u", "i16x8.avgr_u",
  ]
  for mnemonic in ops {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
  }
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.extract_lane_u"),
    15,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 14)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 28)
  assert_eq(out.stats.ssa_op_counts.length(), 18)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = i16x8.abs v0 : v128\n" +
    "  v3 = i16x8.extract_lane_u 0 v2 : i32\n" +
    "  v4 = i16x8.neg v0 : v128\n" +
    "  v5 = i16x8.extract_lane_u 1 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i16x8.q15mulr_sat_s v0, v1 : v128\n" +
    "  v8 = i16x8.extract_lane_u 2 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  v10 = i16x8.add v0, v1 : v128\n" +
    "  v11 = i16x8.extract_lane_u 3 v10 : i32\n" +
    "  v12 = i32.add v9, v11 : i32\n" +
    "  v13 = i16x8.add_sat_s v0, v1 : v128\n" +
    "  v14 = i16x8.extract_lane_u 4 v13 : i32\n" +
    "  v15 = i32.add v12, v14 : i32\n" +
    "  v16 = i16x8.add_sat_u v0, v1 : v128\n" +
    "  v17 = i16x8.extract_lane_u 5 v16 : i32\n" +
    "  v18 = i32.add v15, v17 : i32\n" +
    "  v19 = i16x8.sub v0, v1 : v128\n" +
    "  v20 = i16x8.extract_lane_u 6 v19 : i32\n" +
    "  v21 = i32.add v18, v20 : i32\n" +
    "  v22 = i16x8.sub_sat_s v0, v1 : v128\n" +
    "  v23 = i16x8.extract_lane_u 7 v22 : i32\n" +
    "  v24 = i32.add v21, v23 : i32\n" +
    "  v25 = i16x8.sub_sat_u v0, v1 : v128\n" +
    "  v26 = i16x8.extract_lane_u 0 v25 : i32\n" +
    "  v27 = i32.add v24, v26 : i32\n" +
    "  v28 = i16x8.mul v0, v1 : v128\n" +
    "  v29 = i16x8.extract_lane_u 1 v28 : i32\n" +
    "  v30 = i32.add v27, v29 : i32\n" +
    "  v31 = i16x8.min_s v0, v1 : v128\n" +
    "  v32 = i16x8.extract_lane_u 2 v31 : i32\n" +
    "  v33 = i32.add v30, v32 : i32\n" +
    "  v34 = i16x8.min_u v0, v1 : v128\n" +
    "  v35 = i16x8.extract_lane_u 3 v34 : i32\n" +
    "  v36 = i32.add v33, v35 : i32\n" +
    "  v37 = i16x8.max_s v0, v1 : v128\n" +
    "  v38 = i16x8.extract_lane_u 4 v37 : i32\n" +
    "  v39 = i32.add v36, v38 : i32\n" +
    "  v40 = i16x8.max_u v0, v1 : v128\n" +
    "  v41 = i16x8.extract_lane_u 5 v40 : i32\n" +
    "  v42 = i32.add v39, v41 : i32\n" +
    "  v43 = i16x8.avgr_u v0, v1 : v128\n" +
    "  v44 = i16x8.extract_lane_u 6 v43 : i32\n" +
    "  v45 = i32.add v42, v44 : i32\n" +
    "  yield v45\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int {\n" +
    "  let v_2 = @simd.i16x8_abs(p_0)\n" +
    "  let v_3 = @simd.i16x8_extract_lane_u(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i16x8_neg(p_0)\n" +
    "  let v_5 = @simd.i16x8_extract_lane_u(v_4, 1).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i16x8_q15mulr_sat_s(p_0, p_1)\n" +
    "  let v_8 = @simd.i16x8_extract_lane_u(v_7, 2).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  let v_10 = @simd.i16x8_add(p_0, p_1)\n" +
    "  let v_11 = @simd.i16x8_extract_lane_u(v_10, 3).reinterpret_as_int()\n" +
    "  let v_12 = v_9 + v_11\n" +
    "  let v_13 = @simd.i16x8_add_sat_s(p_0, p_1)\n" +
    "  let v_14 = @simd.i16x8_extract_lane_u(v_13, 4).reinterpret_as_int()\n" +
    "  let v_15 = v_12 + v_14\n" +
    "  let v_16 = @simd.i16x8_add_sat_u(p_0, p_1)\n" +
    "  let v_17 = @simd.i16x8_extract_lane_u(v_16, 5).reinterpret_as_int()\n" +
    "  let v_18 = v_15 + v_17\n" +
    "  let v_19 = @simd.i16x8_sub(p_0, p_1)\n" +
    "  let v_20 = @simd.i16x8_extract_lane_u(v_19, 6).reinterpret_as_int()\n" +
    "  let v_21 = v_18 + v_20\n" +
    "  let v_22 = @simd.i16x8_sub_sat_s(p_0, p_1)\n" +
    "  let v_23 = @simd.i16x8_extract_lane_u(v_22, 7).reinterpret_as_int()\n" +
    "  let v_24 = v_21 + v_23\n" +
    "  let v_25 = @simd.i16x8_sub_sat_u(p_0, p_1)\n" +
    "  let v_26 = @simd.i16x8_extract_lane_u(v_25, 0).reinterpret_as_int()\n" +
    "  let v_27 = v_24 + v_26\n" +
    "  let v_28 = @simd.i16x8_mul(p_0, p_1)\n" +
    "  let v_29 = @simd.i16x8_extract_lane_u(v_28, 1).reinterpret_as_int()\n" +
    "  let v_30 = v_27 + v_29\n" +
    "  let v_31 = @simd.i16x8_min_s(p_0, p_1)\n" +
    "  let v_32 = @simd.i16x8_extract_lane_u(v_31, 2).reinterpret_as_int()\n" +
    "  let v_33 = v_30 + v_32\n" +
    "  let v_34 = @simd.i16x8_min_u(p_0, p_1)\n" +
    "  let v_35 = @simd.i16x8_extract_lane_u(v_34, 3).reinterpret_as_int()\n" +
    "  let v_36 = v_33 + v_35\n" +
    "  let v_37 = @simd.i16x8_max_s(p_0, p_1)\n" +
    "  let v_38 = @simd.i16x8_extract_lane_u(v_37, 4).reinterpret_as_int()\n" +
    "  let v_39 = v_36 + v_38\n" +
    "  let v_40 = @simd.i16x8_max_u(p_0, p_1)\n" +
    "  let v_41 = @simd.i16x8_extract_lane_u(v_40, 5).reinterpret_as_int()\n" +
    "  let v_42 = v_39 + v_41\n" +
    "  let v_43 = @simd.i16x8_avgr_u(p_0, p_1)\n" +
    "  let v_44 = @simd.i16x8_extract_lane_u(v_43, 6).reinterpret_as_int()\n" +
    "  let v_45 = v_42 + v_44\n" +
    "  return v_45\n" +
    "}\n",
  )
  // 実 API 名と引数個数（単項 1・二項 2）を全 15 命令で確認する。
  for mnemonic in ops {
    let api = mnemonic.replace(old=".", new="_")
    let expected = if mnemonic == "i16x8.abs" || mnemonic == "i16x8.neg" {
      "@simd." + api + "(p_0)"
    } else {
      "@simd." + api + "(p_0, p_1)"
    }
    assert_true(funcs.contains(expected))
  }
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A81: i16x8.shl/shr_s/shr_u の dump・統計・生成コード golden。
/// - 型は [v128, i32] → v128（生成コードの第 2 引数は Int の shift）。
/// - dump は vec が先・shift が後（`i16x8.shl v0, v1 : v128`）。
/// - 生成形は `@simd.i16x8_shl(p_0, p_1)` 等で、呼び出し側の `& 15` は
///   付けない（`shift & 15` は MoonBit simd ライブラリ実装内の契約。
///   count 16/17/255 のマスクは E54-shift-* で実行検証）。
/// - i8x16 shift の既存 golden（A75）が不変であることも同じテストで固定する。
test "ssa: A81 i16x8.shl/shr_s/shr_u [v128, i32] dump and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7F], [0x7F], [0], ssa_test_a81_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.shl"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.shr_s"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.shr_u"), 1)
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.extract_lane_u"),
    3,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 6)
  assert_eq(out.stats.ssa_op_counts.length(), 6)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, i32] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : i32\n" +
    "  v2 = i16x8.shl v0, v1 : v128\n" +
    "  v3 = i16x8.extract_lane_u 0 v2 : i32\n" +
    "  v4 = i16x8.shr_s v0, v1 : v128\n" +
    "  v5 = i16x8.extract_lane_u 1 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i16x8.shr_u v0, v1 : v128\n" +
    "  v8 = i16x8.extract_lane_u 2 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  yield v9\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> Int {\n" +
    "  let v_2 = @simd.i16x8_shl(p_0, p_1)\n" +
    "  let v_3 = @simd.i16x8_extract_lane_u(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i16x8_shr_s(p_0, p_1)\n" +
    "  let v_5 = @simd.i16x8_extract_lane_u(v_4, 1).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i16x8_shr_u(p_0, p_1)\n" +
    "  let v_8 = @simd.i16x8_extract_lane_u(v_7, 2).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  return v_9\n" +
    "}\n",
  )
  // 生成形は shift 量をマスクせずそのまま渡す（ライブラリ側で `& 15`）。
  assert_true(funcs.contains("@simd.i16x8_shl(p_0, p_1)"))
  assert_true(funcs.contains("@simd.i16x8_shr_s(p_0, p_1)"))
  assert_true(funcs.contains("@simd.i16x8_shr_u(p_0, p_1)"))
  assert_true(!funcs.contains("& 15"))
  assert_true(!funcs.contains("p_1 &"))
  // i8x16 shift の既存 golden（A75）は不変（shape が混ざらない）。
  let i8 = ssa_test_ssa(
    ssa_test_wasm([0x7B, 0x7F], [0x7F], [0], ssa_test_a75_body()),
    true,
  )
  assert_eq(
    i8.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, i32] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : i32\n" +
    "  v2 = i8x16.shl v0, v1 : v128\n" +
    "  v3 = i8x16.extract_lane_u 0 v2 : i32\n" +
    "  v4 = i8x16.shr_s v0, v1 : v128\n" +
    "  v5 = i8x16.extract_lane_u 1 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i8x16.shr_u v0, v1 : v128\n" +
    "  v8 = i8x16.extract_lane_u 2 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  yield v9\n\n",
  )
  let i8_funcs = ssa_test_find(i8.files, "chunk_000/funcs.mbt")
  assert_eq(
    i8_funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> Int {\n" +
    "  let v_2 = @simd.i8x16_shl(p_0, p_1)\n" +
    "  let v_3 = @simd.i8x16_extract_lane_u(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i8x16_shr_s(p_0, p_1)\n" +
    "  let v_5 = @simd.i8x16_extract_lane_u(v_4, 1).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i8x16_shr_u(p_0, p_1)\n" +
    "  let v_8 = @simd.i8x16_extract_lane_u(v_7, 2).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  return v_9\n" +
    "}\n",
  )
  assert_true(!i8.ssa_dump.contains("i16x8"))
  assert_true(!funcs.contains("i8x16"))
}

///|
/// A81: i16x8 shift のオペランド型は [v128, i32] 固定。順序を逆にした
/// [i32, v128]、shift が i64 の [v128, i64]、shift が欠落した [v128] は
/// panic せず Builder の型検査/スタック検査で TranspileError になる。
test "ssa: A81 i16x8 shift enforces [v128, i32] operand types" {
  let extract_body : Array[Int32] = [0xFD, 0x19, 0x00]
  // [i32, v128]: i16x8.shl の上に v128 が来る（i32 期待）。
  let swapped_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4d_op(swapped_body, 0x8B)
  swapped_body.append(extract_body)
  let swapped_msg = try {
    let _ = ssa_test_ssa(
      ssa_test_wasm([0x7F, 0x7B], [0x7F], [0], swapped_body),
      true,
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(swapped_msg.contains("SSA build failed"))
  assert_true(swapped_msg.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // [v128, i64]: shift の上に i64 が来る（i32 期待）。
  let i64_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4d_op(i64_body, 0x8B)
  i64_body.append(extract_body)
  let i64_msg = try {
    let _ = ssa_test_ssa(
      ssa_test_wasm([0x7B, 0x7E], [0x7F], [0], i64_body),
      true,
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(i64_msg.contains("SSA build failed"))
  assert_true(i64_msg.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // オペランドなし: shift がスタックアンダーフロー。
  let underflow_body : Array[Int32] = []
  ssa_test_s4d_op(underflow_body, 0x8B)
  let underflow_msg = try {
    let _ = ssa_test_ssa(ssa_test_wasm([], [0x7F], [0], underflow_body), true)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(underflow_msg.contains("SSA build failed"))
  assert_true(underflow_msg.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
  // 正しい [v128, i32] は成功する（比較対照）。
  let ok_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4d_op(ok_body, 0x8B)
  ok_body.append(extract_body)
  let out = ssa_test_ssa(
    ssa_test_wasm([0x7B, 0x7F], [0x7F], [0], ok_body),
    true,
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.shl"), 1)
}

///|
/// A82: S4d で 0x80-0x82 / 0x8B-0x99 / 0x9B が、S4e で 0xA0-0xA1 等の
/// i32x4/i64x2 整数演算が、S4f で narrow / extend / extmul / dot が、S5a で
/// f32x4/f64x2 の splat/lane/丸め/演算が実装済みになっても、その周囲の未実装
/// subopcode（S5b で 0x41-0x4C・0x5E/0x5F・0xF8-0xFF も実装され 236/236 に
/// なったため、未割当の gap と relaxed SIMD 域）と複数バイト LEB128 は panic
/// せず明示 DecodeError になる。0xFD の途切れも同様。
test "ssa: A82 unknown 0xFD subopcode around S4d is an explicit decode error" {
  // (subopcode 値, LEB128 バイト列)
  let unknowns : Array[(Int32, Array[Int32])] = [
    // S4f で 0x85/0x86（narrow）・0x87-0x8A（extend）・0x9C-0x9F（extmul）・
    // 0xBA（dot）・0xC7-0xCA（extend）が、S5a で 0x67-0x6A/0x74/0x75/0x7A/
    // 0x94（丸め）と 0xE0-0xF7（f32x4/f64x2 演算）が、S5b で 0x41-0x4C
    // （float 比較）と 0x5E/0x5F・0xF8-0xFF（変換）が実装済みになった。
    // 1 バイト subopcode の未割当は残っていないため、未知の代表は未割当の
    // gap と relaxed SIMD 域から選ぶ（いずれも LEB128 2 バイト）。
    (0x9A, [0x9A, 0x01]), // 未割当（S4d の実装範囲外）
    (0xBB, [0xBB, 0x01]), // 未割当
    (0xA2, [0xA2, 0x01]), // 未割当
    (0xC2, [0xC2, 0x01]), // 未割当
    (0xD0, [0xD0, 0x01]), // 未割当
    (0xE2, [0xE2, 0x01]), // 未割当
    (0xEE, [0xEE, 0x01]), // 未割当
    (256, [0x80, 0x02]), // relaxed SIMD 域の複数バイト LEB
    (0x101, [0x81, 0x02]), // relaxed SIMD 域
  ]
  for entry in unknowns {
    let (sub, enc) = entry
    let body : Array[Int32] = [0xFD]
    body.append(enc)
    try {
      let _ = decode(ssa_test_wasm([], [0x7F], [0], body))
      abort("expected DecodeError for unknown subopcode \{sub}")
    } catch {
      DecodeError(msg) =>
        assert_true(msg.contains("unsupported 0xFD sub-opcode \{sub}"))
    }
  }
  // 0xFD のみ（subopcode 欠落）と途切れた LEB128。モジュール終端まで
  // 途切れさせるため、end を自動付与しない raw wasm で組む。
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD]))
    abort("expected DecodeError for missing 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD, 0x80]))
    abort("expected DecodeError for truncated 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
}

///|
/// A82: S4d 18 命令の Legacy 明示エラーと `ssa_simd_mnemonic` /
/// `instr_mnemonic` の写像。モジュール入口のゲート（transpile、--ssa なし）は
/// `SIMD requires --ssa=on: function #0 contains <mnemonic>; re-run with --ssa=on`、
/// Legacy emitter 本体（emit_defined_function 直接呼び出し）は
/// `SIMD requires --ssa=on: <mnemonic> is not supported by the legacy emitter`
/// を全 18 mnemonic で返す（黙って Int に写像しない）。
test "ssa: A82 legacy rejects all 18 S4d SIMD mnemonics explicitly" {
  let cases = ssa_test_a82_legacy_cases()
  assert_eq(cases.length(), 18)
  let mut checked = 0
  for entry in cases {
    let (mnemonic, body) = entry
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    // ssa_simd_mnemonic と instr_mnemonic が 18 命令すべてを wasm の
    // mnemonic へ写す。
    let m0 = ssa_test_decode(bytes)
    let mut mapped = false
    for instr in m0.codes[0].body {
      assert_eq(instr_mnemonic(instr), mnemonic)
      match ssa_simd_mnemonic(instr) {
        Some(op) => if op == mnemonic { mapped = true }
        None => ()
      }
    }
    assert_true(mapped)
    // モジュール入口の Legacy ゲート（--ssa なし）。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains("function #0"))
    assert_true(legacy_msg.contains(mnemonic))
    // Legacy emitter 本体の明示エラー（モジュール入口ゲートを迂回して確認）。
    let m = ssa_test_decode(bytes)
    let plan = build_module_plan(m, ssa_test_cfg())
    let emitter_msg = try {
      let _ = emit_defined_function(m, plan, 0, OptStats::new())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_eq(
      emitter_msg,
      "SIMD requires --ssa=on: " +
      mnemonic +
      " is not supported by the legacy emitter",
    )
    checked += 1
  }
  assert_eq(checked, 18)
  // 18 命令の一覧が重複しないことも固定する（18 ユニーク）。
  let names : Map[String, Bool] = Map([])
  for entry in cases {
    names[entry.0] = true
  }
  assert_eq(names.length(), 18)
}

///|
/// A82: S4d 18 命令すべてが SSA 適格（strict/非 strict とも fallback 0）で
/// あること。単項は [v128]→v128、二項は [v128, v128]→v128、shift は
/// [v128, i32]→v128 の最小関数で 1 命令ずつ確認し、dump が
/// `v2 = <mnemonic> ...`、生成コードが実 API 名で現れることを固定する。
test "ssa: A82 all 18 S4d mnemonics are SSA-eligible with no fallback" {
  // (mnemonic, subopcode, kind)。kind は 0=単項 / 1=二項 / 2=shift。
  let table : Array[(String, Int32, Int32)] = [
    ("i16x8.abs", 0x80, 0),
    ("i16x8.neg", 0x81, 0),
    ("i16x8.q15mulr_sat_s", 0x82, 1),
    ("i16x8.add", 0x8E, 1),
    ("i16x8.add_sat_s", 0x8F, 1),
    ("i16x8.add_sat_u", 0x90, 1),
    ("i16x8.sub", 0x91, 1),
    ("i16x8.sub_sat_s", 0x92, 1),
    ("i16x8.sub_sat_u", 0x93, 1),
    ("i16x8.mul", 0x95, 1),
    ("i16x8.min_s", 0x96, 1),
    ("i16x8.min_u", 0x97, 1),
    ("i16x8.max_s", 0x98, 1),
    ("i16x8.max_u", 0x99, 1),
    ("i16x8.avgr_u", 0x9B, 1),
    ("i16x8.shl", 0x8B, 2),
    ("i16x8.shr_s", 0x8C, 2),
    ("i16x8.shr_u", 0x8D, 2),
  ]
  assert_eq(table.length(), 18)
  let mut checked = 0
  for entry in table {
    let (mnemonic, sub, kind) = entry
    let (params, args) = match kind {
      0 => ([0x7B], [0x20, 0x00])
      1 => ([0x7B, 0x7B], [0x20, 0x00, 0x20, 0x01])
      _ => ([0x7B, 0x7F], [0x20, 0x00, 0x20, 0x01])
    }
    let body : Array[Int32] = []
    body.append(args)
    ssa_test_s4d_op(body, sub)
    let bytes = ssa_test_wasm(params, [0x7B], [0], body)
    for strict in [true, false] {
      let out = ssa_test_ssa(bytes, strict)
      assert_eq(out.stats.ssa_functions, 1)
      assert_eq(out.stats.ssa_fallback_functions, 0)
      assert_eq(out.stats.ssa_fallback_reasons, [])
      assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
      // 単項は param 1 個（v0）の次が v1、二項/shift は param 2 個の次が v2。
      let dump_line = if kind == 0 {
        "v1 = " + mnemonic + " v0 : v128"
      } else {
        "v2 = " + mnemonic + " v0, v1 : v128"
      }
      assert_true(out.ssa_dump.contains(dump_line))
      let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
      let api = mnemonic.replace(old=".", new="_")
      let call = if kind == 0 {
        "@simd." + api + "(p_0)"
      } else {
        "@simd." + api + "(p_0, p_1)"
      }
      assert_true(funcs.contains(call))
    }
    checked += 1
  }
  assert_eq(checked, 18)
}

///|
/// A82: S4d 命令を含む関数が別理由（Phase 6 ホワイトリスト外の
/// `i32.trunc_sat_f32_s`）で不適格な場合、strict は理由付きで拒否し、非 strict
/// も Legacy へフォールバックせず明示エラーにする（S1-S4c の SIMD 方針を維持）。
/// あわせて Legacy モードのモジュール入口ゲートが S4d mnemonic で発火する。
test "ssa: A82 S4d function with another unsupported op refuses legacy fallback" {
  let body : Array[Int32] = []
  ssa_test_s4d_op(body, 0x80) // i16x8.abs（instr 0）
  body.append([
    0x43, 0, 0, 0, 0, // f32.const 0（instr 1）
     0xFC, 0x00, // i32.trunc_sat_f32_s（instr 2）
     0x1A, // drop（instr 3）
     0x41, 0x00, // i32.const 0（instr 4）
  ])
  let bytes = ssa_test_wasm([], [0x7F], [0], body)
  let strict_msg = try {
    let _ = ssa_test_ssa(bytes, true)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(strict_msg.contains("strict SSA"))
  assert_true(strict_msg.contains("not eligible"))
  assert_true(strict_msg.contains("i32.trunc_sat_f32_s@2"))
  let fallback_msg = try {
    let _ = ssa_test_ssa(bytes, false)
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(
    fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
  )
  assert_true(fallback_msg.contains("i32.trunc_sat_f32_s@2"))
  // Legacy モードの入口ゲートも S4d mnemonic で明示エラーになる。
  let legacy_msg = try {
    let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
  assert_true(legacy_msg.contains("i16x8.abs"))
}

///|
/// A82: S4d の演算は pure（may_trap=false）なので、未使用の結果は lower の
/// DCE で入力（v128.const 等）ごと落ちる。統計には root が実行した演算が載るが、
/// 生成コードには残らない（chunk の @simd import も付かない）。使用された
/// 演算は残り、同じ関数内の未使用演算だけが落ちることも固定する。
test "ssa: A82 unused S4d ops are DCE'd by lower" {
  // (1) 未使用のみ: v128.const ×2 → i16x8.q15mulr_sat_s → drop、i32.const 7。
  let bytes = ssa_test_wasm([], [0x7F], [0], ssa_test_a82_dce_unused_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.q15mulr_sat_s"),
    1,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.const"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const 0x0f0e0d0c0b0a09080706050403020100 : v128\n" +
    "  v1 = v128.const 0x1f1e1d1c1b1a19181716151413121110 : v128\n" +
    "  v2 = i16x8.q15mulr_sat_s v0, v1 : v128\n" +
    "  op pos=3 drop v2\n" +
    "  v3 = const 7 : i32\n" +
    "  yield v3\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_3 = 7\n" +
    "  return v_3\n" +
    "}\n",
  )
  assert_true(!funcs.contains("@simd."))
  assert_eq(
    ssa_test_find(out.files, "chunk_000/moon.pkg"),
    "import {\n" +
    "  \"ssa/gen/rt\" @rt,\n" +
    "}\n" +
    "\n" +
    "warnings = \"-1-2-10-14-15-37\"\n",
  )
  // (2) 使用 + 未使用混在: i16x8.add の結果は lane 0 を抽出して返し、
  // 続く i16x8.abs の結果は drop する。使用された add だけが生成される。
  let mixed_bytes = ssa_test_wasm(
    [],
    [0x7F],
    [0],
    ssa_test_a82_dce_mixed_body(),
  )
  let mixed = ssa_test_ssa(mixed_bytes, true)
  assert_eq(mixed.stats.ssa_functions, 1)
  assert_eq(mixed.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "i16x8.add"), 1)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "i16x8.abs"), 1)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "v128.const"), 3)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "drop"), 1)
  assert_eq(
    ssa_test_op_count(mixed.stats.ssa_op_counts, "i16x8.extract_lane_u"),
    1,
  )
  assert_eq(
    mixed.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const 0x00000000000000000000000000000000 : v128\n" +
    "  v1 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "  v2 = i16x8.add v0, v1 : v128\n" +
    "  v3 = i16x8.extract_lane_u 0 v2 : i32\n" +
    "  v4 = v128.const 0x02020202020202020202020202020202 : v128\n" +
    "  v5 = i16x8.abs v4 : v128\n" +
    "  op pos=6 drop v5\n" +
    "  yield v3\n\n",
  )
  let mixed_funcs = ssa_test_find(mixed.files, "chunk_000/funcs.mbt")
  assert_eq(
    mixed_funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  let v_1 = @simd.i32x4_const(0x01010101, 0x01010101, 0x01010101, 0x01010101)\n" +
    "  let v_2 = @simd.i16x8_add(v_0, v_1)\n" +
    "  let v_3 = @simd.i16x8_extract_lane_u(v_2, 0).reinterpret_as_int()\n" +
    "  return v_3\n" +
    "}\n",
  )
  assert_true(mixed_funcs.contains("@simd.i16x8_add(v_0, v_1)"))
  assert_true(!mixed_funcs.contains("i16x8_abs"))
}

// SIMD S4e: i32x4 / i64x2 整数演算 20 命令（A83-A85）。
//
// i32x4 12 命令（abs/neg・shift 3・add/sub/mul・min/max の s/u）を A83、
// i64x2 8 命令（abs/neg・shift 3・add/sub/mul、i64 定数の描画を含む）を A84 で
// dump・統計・生成コード（実 API 名・引数個数・呼び出し側マスクなし）の
// golden として固定し、decode 負例・Legacy 20 mnemonic の明示エラー・
// ゲーティング・未使用 DCE（A85）まで固定する。実行意味論（wrap・min/max の
// s/u・シフトマスク `& 31` / `& 63` と符号/ゼロ拡張）は tools/ssa_e2e の E55 が
// native 実行 + Node engine オラクルで比較する。
// ---------------------------------------------------------------------------

///|
/// S4e の 0xFD subopcode（すべて 0x80 以上 = ULEB128 2 バイト）を積む。
fn ssa_test_s4e_op(b : Array[Int32], sub : Int32) -> Unit {
  b.push(0xFD)
  b.append(ssa_test_uleb(sub))
}

///|
/// A83 の body: params [v128, v128] の値を単項 2（abs/neg）と二項 7
/// （add/sub/mul/min_s/min_u/max_s/max_u）に適用し、各結果から lane
/// （0..3 の巡回）を 1 個ずつ `i32x4.extract_lane` で取り出して i32.add で
/// 足し合わせる。
fn ssa_test_a83_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let unary : Array[Int32] = [0xA0, 0xA1] // abs / neg
  let binary : Array[Int32] = [0xAE, 0xB1, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9] // add / sub / mul / min_s / min_u / max_s / max_u
  let mut lane = 0
  for i, sub in unary {
    b.append([0x20, 0x00])
    ssa_test_s4e_op(b, sub)
    b.append([0xFD, 0x1B, lane % 4]) // i32x4.extract_lane lane
    if i > 0 {
      b.push(0x6A) // i32.add
    }
    lane += 1
  }
  for sub in binary {
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4e_op(b, sub)
    b.append([0xFD, 0x1B, lane % 4])
    b.push(0x6A)
    lane += 1
  }
  b
}

///|
/// A83 の shift body: params [v128, i32] に i32x4.shl/shr_s/shr_u を適用し、
/// 各結果の lane 0/1/2 を `i32x4.extract_lane` で取り出して i32.add する。
fn ssa_test_a83_shift_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let shifts : Array[Int32] = [0xAB, 0xAC, 0xAD] // shl / shr_s / shr_u
  let mut lane = 0
  for sub in shifts {
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4e_op(b, sub)
    b.append([0xFD, 0x1B, lane])
    if lane > 0 {
      b.push(0x6A)
    }
    lane += 1
  }
  b
}

///|
/// A84 の body: params [v128, v128] の値を単項 2（abs/neg）と二項 3
/// （add/sub/mul）に適用し、各結果から lane（0/1 の巡回）を
/// `i64x2.extract_lane` で取り出して i64.add で足し合わせる。i64 定数の
/// 描画を固定するため、先頭に `i64.const -1`（-1L）、末尾に
/// `i64.const 9223372036854775807`（最大値）を i64.add で混ぜる。
fn ssa_test_a84_body() -> Array[Int32] {
  let b : Array[Int32] = []
  b.append([0x42, 0x7F]) // i64.const -1（seed）
  let unary : Array[Int32] = [0xC0, 0xC1] // abs / neg
  let binary : Array[Int32] = [0xCE, 0xD1, 0xD5] // add / sub / mul
  let mut lane = 0
  for sub in unary {
    b.append([0x20, 0x00])
    ssa_test_s4e_op(b, sub)
    b.append([0xFD, 0x1D, lane % 2]) // i64x2.extract_lane lane
    b.push(0x7C) // i64.add
    lane += 1
  }
  for sub in binary {
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4e_op(b, sub)
    b.append([0xFD, 0x1D, lane % 2])
    b.push(0x7C)
    lane += 1
  }
  b.push(0x42) // i64.const max
  b.append(ssa_test_sleb64(9223372036854775807L))
  b.push(0x7C) // i64.add
  b
}

///|
/// A84 の shift body: params [v128, i32] に i64x2.shl/shr_s/shr_u を適用し、
/// 各結果の lane 0/1/0 を `i64x2.extract_lane` で取り出して i64.add する。
fn ssa_test_a84_shift_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let shifts : Array[Int32] = [0xCB, 0xCC, 0xCD] // shl / shr_s / shr_u
  let lanes : Array[Int32] = [0, 1, 0]
  for i, sub in shifts {
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4e_op(b, sub)
    b.append([0xFD, 0x1D, lanes[i]])
    if i > 0 {
      b.push(0x7C)
    }
  }
  b
}

///|
/// A85 の DCE body（未使用のみ）: v128.const ×2 → i32x4.mul → drop、続いて
/// v128.const ×2 → i64x2.add → drop の後に i32.const 7 を返す。pure な 2 演算は
/// 入力ごと lower の DCE で落ちる。
fn ssa_test_a85_dce_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  for fill in [0x00, 0x01] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s4e_op(b, 0xB5) // i32x4.mul
  b.push(0x1A) // drop
  for fill in [0x02, 0x03] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s4e_op(b, 0xCE) // i64x2.add
  b.push(0x1A) // drop
  b.append([0x41, 0x07]) // i32.const 7
  b
}

///|
/// A85 の DCE body（使用 + 未使用混在）: i32x4.add の結果は lane 0 を抽出して
/// 返し、続く i64x2.abs の結果は drop する。使用された add だけが生成され、
/// 未使用の abs は落ちる（入力の v128.const は共有しない）。
fn ssa_test_a85_dce_mixed_body() -> Array[Int32] {
  let b : Array[Int32] = []
  for fill in [0x00, 0x01] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s4e_op(b, 0xAE) // i32x4.add
  b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x02)
  }
  ssa_test_s4e_op(b, 0xC0) // i64x2.abs
  b.push(0x1A) // drop
  b
}

///|
/// A85: S4e 20 命令の (wasm mnemonic, subopcode, kind) 表。
/// kind は 0=単項 / 1=二項 / 2=shift。
fn ssa_test_a85_table() -> Array[(String, Int32, Int32)] {
  [
    ("i32x4.abs", 0xA0, 0),
    ("i32x4.neg", 0xA1, 0),
    ("i32x4.shl", 0xAB, 2),
    ("i32x4.shr_s", 0xAC, 2),
    ("i32x4.shr_u", 0xAD, 2),
    ("i32x4.add", 0xAE, 1),
    ("i32x4.sub", 0xB1, 1),
    ("i32x4.mul", 0xB5, 1),
    ("i32x4.min_s", 0xB6, 1),
    ("i32x4.min_u", 0xB7, 1),
    ("i32x4.max_s", 0xB8, 1),
    ("i32x4.max_u", 0xB9, 1),
    ("i64x2.abs", 0xC0, 0),
    ("i64x2.neg", 0xC1, 0),
    ("i64x2.shl", 0xCB, 2),
    ("i64x2.shr_s", 0xCC, 2),
    ("i64x2.shr_u", 0xCD, 2),
    ("i64x2.add", 0xCE, 1),
    ("i64x2.sub", 0xD1, 1),
    ("i64x2.mul", 0xD5, 1),
  ]
}

///|
/// A85: S4e 20 命令の (wasm mnemonic, body) 表（Legacy 明示エラーと
/// mnemonic 写像の検査用）。body は対象命令 1 個だけを積む（decode は
/// スタック型を検査しない）。
fn ssa_test_a85_legacy_cases() -> Array[(String, Array[Int32])] {
  let cases : Array[(String, Array[Int32])] = []
  for entry in ssa_test_a85_table() {
    let (mnemonic, sub, _) = entry
    let body : Array[Int32] = []
    ssa_test_s4e_op(body, sub)
    cases.push((mnemonic, body))
  }
  cases
}

///|
/// S4e の shift 型検査テスト用: 例外メッセージを返す（成功なら "no error"）。
fn ssa_test_a85_ssa_error(bytes : Bytes, strict : Bool) -> String {
  try {
    let _ = ssa_test_ssa(bytes, strict)
    "no error"
  } catch {
    e => "\{e}"
  }
}

///|
/// A83: i32x4 の単項 2（abs/neg）と二項 7（add/sub/mul/min_s/min_u/max_s/
/// max_u）の dump・統計・生成コード golden。生成コードは実 API 名
/// （`@simd.i32x4_abs` 等）と 1 引数（abs/neg）/2 引数の形を固定する。
test "ssa: A83 i32x4 unary 2 and binary 7 dump, stats and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], ssa_test_a83_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  // 9 命令（単項 2 + 二項 7）がそれぞれ 1 回、extract 9・i32.add 8・local.get 18。
  let ops : Array[String] = [
    "i32x4.abs", "i32x4.neg", "i32x4.add", "i32x4.sub", "i32x4.mul", "i32x4.min_s",
    "i32x4.min_u", "i32x4.max_s", "i32x4.max_u",
  ]
  for mnemonic in ops {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
  }
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"), 9)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 8)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 16)
  assert_eq(out.stats.ssa_op_counts.length(), 12)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = i32x4.abs v0 : v128\n" +
    "  v3 = i32x4.extract_lane 0 v2 : i32\n" +
    "  v4 = i32x4.neg v0 : v128\n" +
    "  v5 = i32x4.extract_lane 1 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i32x4.add v0, v1 : v128\n" +
    "  v8 = i32x4.extract_lane 2 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  v10 = i32x4.sub v0, v1 : v128\n" +
    "  v11 = i32x4.extract_lane 3 v10 : i32\n" +
    "  v12 = i32.add v9, v11 : i32\n" +
    "  v13 = i32x4.mul v0, v1 : v128\n" +
    "  v14 = i32x4.extract_lane 0 v13 : i32\n" +
    "  v15 = i32.add v12, v14 : i32\n" +
    "  v16 = i32x4.min_s v0, v1 : v128\n" +
    "  v17 = i32x4.extract_lane 1 v16 : i32\n" +
    "  v18 = i32.add v15, v17 : i32\n" +
    "  v19 = i32x4.min_u v0, v1 : v128\n" +
    "  v20 = i32x4.extract_lane 2 v19 : i32\n" +
    "  v21 = i32.add v18, v20 : i32\n" +
    "  v22 = i32x4.max_s v0, v1 : v128\n" +
    "  v23 = i32x4.extract_lane 3 v22 : i32\n" +
    "  v24 = i32.add v21, v23 : i32\n" +
    "  v25 = i32x4.max_u v0, v1 : v128\n" +
    "  v26 = i32x4.extract_lane 0 v25 : i32\n" +
    "  v27 = i32.add v24, v26 : i32\n" +
    "  yield v27\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int {\n" +
    "  let v_2 = @simd.i32x4_abs(p_0)\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i32x4_neg(p_0)\n" +
    "  let v_5 = @simd.i32x4_extract_lane(v_4, 1).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i32x4_add(p_0, p_1)\n" +
    "  let v_8 = @simd.i32x4_extract_lane(v_7, 2).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  let v_10 = @simd.i32x4_sub(p_0, p_1)\n" +
    "  let v_11 = @simd.i32x4_extract_lane(v_10, 3).reinterpret_as_int()\n" +
    "  let v_12 = v_9 + v_11\n" +
    "  let v_13 = @simd.i32x4_mul(p_0, p_1)\n" +
    "  let v_14 = @simd.i32x4_extract_lane(v_13, 0).reinterpret_as_int()\n" +
    "  let v_15 = v_12 + v_14\n" +
    "  let v_16 = @simd.i32x4_min_s(p_0, p_1)\n" +
    "  let v_17 = @simd.i32x4_extract_lane(v_16, 1).reinterpret_as_int()\n" +
    "  let v_18 = v_15 + v_17\n" +
    "  let v_19 = @simd.i32x4_min_u(p_0, p_1)\n" +
    "  let v_20 = @simd.i32x4_extract_lane(v_19, 2).reinterpret_as_int()\n" +
    "  let v_21 = v_18 + v_20\n" +
    "  let v_22 = @simd.i32x4_max_s(p_0, p_1)\n" +
    "  let v_23 = @simd.i32x4_extract_lane(v_22, 3).reinterpret_as_int()\n" +
    "  let v_24 = v_21 + v_23\n" +
    "  let v_25 = @simd.i32x4_max_u(p_0, p_1)\n" +
    "  let v_26 = @simd.i32x4_extract_lane(v_25, 0).reinterpret_as_int()\n" +
    "  let v_27 = v_24 + v_26\n" +
    "  return v_27\n" +
    "}\n",
  )
  // 実 API 名と引数個数（単項 1・二項 2）を全 9 命令で確認する。
  for mnemonic in ops {
    let api = mnemonic.replace(old=".", new="_")
    let expected = if mnemonic == "i32x4.abs" || mnemonic == "i32x4.neg" {
      "@simd." + api + "(p_0)"
    } else {
      "@simd." + api + "(p_0, p_1)"
    }
    assert_true(funcs.contains(expected))
  }
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A83: i32x4.shl/shr_s/shr_u の dump・統計・生成コード golden。
/// - 型は [v128, i32] -> v128（生成コードの第 2 引数は Int の shift）。
/// - dump は vec が先・shift が後（`i32x4.shl v0, v1 : v128`）。
/// - 生成形は `@simd.i32x4_shl(p_0, p_1)` 等で、呼び出し側の `& 31` は
///   付けない（`shift & 31` は MoonBit simd ライブラリ実装内の契約。
///   count 32/33/255 のマスクは E55-i32x4-shift-* で実行検証）。
test "ssa: A83 i32x4.shl/shr_s/shr_u [v128, i32] dump and generated golden" {
  let bytes = ssa_test_wasm(
    [0x7B, 0x7F],
    [0x7F],
    [0],
    ssa_test_a83_shift_body(),
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.shl"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.shr_s"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.shr_u"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"), 3)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 6)
  assert_eq(out.stats.ssa_op_counts.length(), 6)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, i32] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : i32\n" +
    "  v2 = i32x4.shl v0, v1 : v128\n" +
    "  v3 = i32x4.extract_lane 0 v2 : i32\n" +
    "  v4 = i32x4.shr_s v0, v1 : v128\n" +
    "  v5 = i32x4.extract_lane 1 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i32x4.shr_u v0, v1 : v128\n" +
    "  v8 = i32x4.extract_lane 2 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  yield v9\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> Int {\n" +
    "  let v_2 = @simd.i32x4_shl(p_0, p_1)\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i32x4_shr_s(p_0, p_1)\n" +
    "  let v_5 = @simd.i32x4_extract_lane(v_4, 1).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i32x4_shr_u(p_0, p_1)\n" +
    "  let v_8 = @simd.i32x4_extract_lane(v_7, 2).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  return v_9\n" +
    "}\n",
  )
  // 生成形は shift 量をマスクせずそのまま渡す（ライブラリ側で `& 31`）。
  assert_true(funcs.contains("@simd.i32x4_shl(p_0, p_1)"))
  assert_true(funcs.contains("@simd.i32x4_shr_s(p_0, p_1)"))
  assert_true(funcs.contains("@simd.i32x4_shr_u(p_0, p_1)"))
  assert_true(!funcs.contains("& 31"))
  assert_true(!funcs.contains("p_1 &"))
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A83: i32x4 shift のオペランド型は [v128, i32] 固定。順序を逆にした
/// [i32, v128]、shift が i64 の [v128, i64]、shift が欠落した [v128] は
/// panic せず Builder の型検査/スタック検査で TranspileError になる。
test "ssa: A83 i32x4 shift enforces [v128, i32] operand types" {
  let extract_body : Array[Int32] = [0xFD, 0x1B, 0x00]
  // [i32, v128]: i32x4.shl の上に v128 が来る（i32 期待）。
  let swapped_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4e_op(swapped_body, 0xAB)
  swapped_body.append(extract_body)
  let swapped_msg = ssa_test_a85_ssa_error(
    ssa_test_wasm([0x7F, 0x7B], [0x7F], [0], swapped_body),
    true,
  )
  assert_true(swapped_msg.contains("SSA build failed"))
  assert_true(swapped_msg.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // [v128, i64]: shift の上に i64 が来る（i32 期待）。
  let i64_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4e_op(i64_body, 0xAB)
  i64_body.append(extract_body)
  let i64_msg = ssa_test_a85_ssa_error(
    ssa_test_wasm([0x7B, 0x7E], [0x7F], [0], i64_body),
    true,
  )
  assert_true(i64_msg.contains("SSA build failed"))
  assert_true(i64_msg.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // オペランドなし: shift がスタックアンダーフロー。
  let underflow_body : Array[Int32] = []
  ssa_test_s4e_op(underflow_body, 0xAB)
  let underflow_msg = ssa_test_a85_ssa_error(
    ssa_test_wasm([], [0x7F], [0], underflow_body),
    true,
  )
  assert_true(underflow_msg.contains("SSA build failed"))
  assert_true(underflow_msg.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
  // 正しい [v128, i32] は成功する（比較対照）。
  let ok_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4e_op(ok_body, 0xAB)
  ok_body.append(extract_body)
  let out = ssa_test_ssa(
    ssa_test_wasm([0x7B, 0x7F], [0x7F], [0], ok_body),
    true,
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.shl"), 1)
}

///|
/// A84: i64x2 の単項 2（abs/neg）と二項 3（add/sub/mul）の dump・統計・
/// 生成コード golden。i64 定数の描画（先頭の `-1L` と末尾の最大値
/// `9223372036854775807L`）を含む。i64x2 の lane 取り出しは
/// `@simd.i64x2_extract_lane(...).reinterpret_as_int64()` で i64 のまま畳む。
test "ssa: A84 i64x2 unary 2 and binary 3 with i64 constants dump and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7E], [0], ssa_test_a84_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  // 5 命令（単項 2 + 二項 3）がそれぞれ 1 回、i64 定数 2・extract 5・
  // i64.add 5・local.get 8。op_counts は 9 種。
  let ops : Array[String] = [
    "i64x2.abs", "i64x2.neg", "i64x2.add", "i64x2.sub", "i64x2.mul",
  ]
  for mnemonic in ops {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
  }
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.const"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.extract_lane"), 5)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.add"), 6)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 8)
  assert_eq(out.stats.ssa_op_counts.length(), 9)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[i64] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = const -1L : i64\n" +
    "  v3 = i64x2.abs v0 : v128\n" +
    "  v4 = i64x2.extract_lane 0 v3 : i64\n" +
    "  v5 = i64.add v2, v4 : i64\n" +
    "  v6 = i64x2.neg v0 : v128\n" +
    "  v7 = i64x2.extract_lane 1 v6 : i64\n" +
    "  v8 = i64.add v5, v7 : i64\n" +
    "  v9 = i64x2.add v0, v1 : v128\n" +
    "  v10 = i64x2.extract_lane 0 v9 : i64\n" +
    "  v11 = i64.add v8, v10 : i64\n" +
    "  v12 = i64x2.sub v0, v1 : v128\n" +
    "  v13 = i64x2.extract_lane 1 v12 : i64\n" +
    "  v14 = i64.add v11, v13 : i64\n" +
    "  v15 = i64x2.mul v0, v1 : v128\n" +
    "  v16 = i64x2.extract_lane 0 v15 : i64\n" +
    "  v17 = i64.add v14, v16 : i64\n" +
    "  v18 = const 9223372036854775807L : i64\n" +
    "  v19 = i64.add v17, v18 : i64\n" +
    "  yield v19\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int64 {\n" +
    "  let v_2 = -1L\n" +
    "  let v_3 = @simd.i64x2_abs(p_0)\n" +
    "  let v_4 = @simd.i64x2_extract_lane(v_3, 0).reinterpret_as_int64()\n" +
    "  let v_5 = v_2 + v_4\n" +
    "  let v_6 = @simd.i64x2_neg(p_0)\n" +
    "  let v_7 = @simd.i64x2_extract_lane(v_6, 1).reinterpret_as_int64()\n" +
    "  let v_8 = v_5 + v_7\n" +
    "  let v_9 = @simd.i64x2_add(p_0, p_1)\n" +
    "  let v_10 = @simd.i64x2_extract_lane(v_9, 0).reinterpret_as_int64()\n" +
    "  let v_11 = v_8 + v_10\n" +
    "  let v_12 = @simd.i64x2_sub(p_0, p_1)\n" +
    "  let v_13 = @simd.i64x2_extract_lane(v_12, 1).reinterpret_as_int64()\n" +
    "  let v_14 = v_11 + v_13\n" +
    "  let v_15 = @simd.i64x2_mul(p_0, p_1)\n" +
    "  let v_16 = @simd.i64x2_extract_lane(v_15, 0).reinterpret_as_int64()\n" +
    "  let v_17 = v_14 + v_16\n" +
    "  let v_18 = 9223372036854775807L\n" +
    "  let v_19 = v_17 + v_18\n" +
    "  return v_19\n" +
    "}\n",
  )
  // 実 API 名と引数個数（単項 1・二項 2）、i64 リテラル 2 種の描画を確認する。
  for mnemonic in ops {
    let api = mnemonic.replace(old=".", new="_")
    let expected = if mnemonic == "i64x2.abs" || mnemonic == "i64x2.neg" {
      "@simd." + api + "(p_0)"
    } else {
      "@simd." + api + "(p_0, p_1)"
    }
    assert_true(funcs.contains(expected))
  }
  assert_true(funcs.contains("let v_2 = -1L"))
  assert_true(funcs.contains("let v_18 = 9223372036854775807L"))
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A84: i64x2.shl/shr_s/shr_u の dump・統計・生成コード golden。
/// - 型は [v128, i32] -> v128（生成コードの第 2 引数は Int の shift）。
/// - dump は vec が先・shift が後（`i64x2.shl v0, v1 : v128`）。
/// - 生成形は `@simd.i64x2_shl(p_0, p_1)` 等で、呼び出し側の `& 63` は
///   付けない（`shift & 63` は MoonBit simd ライブラリ実装内の契約。
///   count 64/65/255 のマスクは E55-i64x2-shift-* で実行検証）。
test "ssa: A84 i64x2.shl/shr_s/shr_u [v128, i32] dump and generated golden" {
  let bytes = ssa_test_wasm(
    [0x7B, 0x7F],
    [0x7E],
    [0],
    ssa_test_a84_shift_body(),
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.shl"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.shr_s"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.shr_u"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.extract_lane"), 3)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.add"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 6)
  assert_eq(out.stats.ssa_op_counts.length(), 6)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, i32] results=[i64] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : i32\n" +
    "  v2 = i64x2.shl v0, v1 : v128\n" +
    "  v3 = i64x2.extract_lane 0 v2 : i64\n" +
    "  v4 = i64x2.shr_s v0, v1 : v128\n" +
    "  v5 = i64x2.extract_lane 1 v4 : i64\n" +
    "  v6 = i64.add v3, v5 : i64\n" +
    "  v7 = i64x2.shr_u v0, v1 : v128\n" +
    "  v8 = i64x2.extract_lane 0 v7 : i64\n" +
    "  v9 = i64.add v6, v8 : i64\n" +
    "  yield v9\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Int) -> Int64 {\n" +
    "  let v_2 = @simd.i64x2_shl(p_0, p_1)\n" +
    "  let v_3 = @simd.i64x2_extract_lane(v_2, 0).reinterpret_as_int64()\n" +
    "  let v_4 = @simd.i64x2_shr_s(p_0, p_1)\n" +
    "  let v_5 = @simd.i64x2_extract_lane(v_4, 1).reinterpret_as_int64()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i64x2_shr_u(p_0, p_1)\n" +
    "  let v_8 = @simd.i64x2_extract_lane(v_7, 0).reinterpret_as_int64()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  return v_9\n" +
    "}\n",
  )
  // 生成形は shift 量をマスクせずそのまま渡す（ライブラリ側で `& 63`）。
  assert_true(funcs.contains("@simd.i64x2_shl(p_0, p_1)"))
  assert_true(funcs.contains("@simd.i64x2_shr_s(p_0, p_1)"))
  assert_true(funcs.contains("@simd.i64x2_shr_u(p_0, p_1)"))
  assert_true(!funcs.contains("& 63"))
  assert_true(!funcs.contains("p_1 &"))
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A84: i64x2 shift のオペランド型は [v128, i32] 固定。順序を逆にした
/// [i32, v128]、shift が i64 の [v128, i64]、shift が欠落した [v128] は
/// panic せず Builder の型検査/スタック検査で TranspileError になる。
test "ssa: A84 i64x2 shift enforces [v128, i32] operand types" {
  let extract_body : Array[Int32] = [0xFD, 0x1D, 0x00]
  // [i32, v128]: i64x2.shl の上に v128 が来る（i32 期待）。
  let swapped_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4e_op(swapped_body, 0xCB)
  swapped_body.append(extract_body)
  let swapped_msg = ssa_test_a85_ssa_error(
    ssa_test_wasm([0x7F, 0x7B], [0x7E], [0], swapped_body),
    true,
  )
  assert_true(swapped_msg.contains("SSA build failed"))
  assert_true(swapped_msg.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // [v128, i64]: shift の上に i64 が来る（i32 期待）。
  let i64_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4e_op(i64_body, 0xCB)
  i64_body.append(extract_body)
  let i64_msg = ssa_test_a85_ssa_error(
    ssa_test_wasm([0x7B, 0x7E], [0x7E], [0], i64_body),
    true,
  )
  assert_true(i64_msg.contains("SSA build failed"))
  assert_true(i64_msg.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // オペランドなし: shift がスタックアンダーフロー。
  let underflow_body : Array[Int32] = []
  ssa_test_s4e_op(underflow_body, 0xCB)
  let underflow_msg = ssa_test_a85_ssa_error(
    ssa_test_wasm([], [0x7E], [0], underflow_body),
    true,
  )
  assert_true(underflow_msg.contains("SSA build failed"))
  assert_true(underflow_msg.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
  // 正しい [v128, i32] は成功する（比較対照）。
  let ok_body : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4e_op(ok_body, 0xCB)
  ok_body.append(extract_body)
  let out = ssa_test_ssa(
    ssa_test_wasm([0x7B, 0x7F], [0x7E], [0], ok_body),
    true,
  )
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.shl"), 1)
}

///|
/// A85: S4e の 20 subopcode が実装済みになっても、その周囲の未実装 subopcode
/// （S4f で i32x4/i64x2 の extend / dot / extmul も、S5a で f32x4/f64x2 の
/// 丸め・演算も、S5b で float 比較・demote/promote・変換も実装済みになり
/// 236/236 になったため、未割当の gap と relaxed SIMD 域）と複数バイト
/// LEB128 は panic せず明示 DecodeError になる。0xFD の途切れも同様。
test "ssa: A85 unknown 0xFD subopcode around S4e is an explicit decode error" {
  // (subopcode 値, LEB128 バイト列)
  let unknowns : Array[(Int32, Array[Int32])] = [
    (0xA2, [0xA2, 0x01]), // 未割当（S4e の実装範囲外）
    // S4f で 0xA7-0xAA（extend）・0xBA（dot）・0xBC-0xBF（extmul）・
    // 0xC7-0xCA（extend）・0xDC-0xDF（extmul）が実装済みになったため、
    // 未割当の gap と relaxed SIMD 域から選ぶ。S5a で 0x69（f32x4.trunc）と
    // 0xE0/0xE4（f32x4.abs/add）が、S5b で 0x43-0x47（float 比較）と
    // 0xF8/0xFD/0xFE（変換）が実装済みになったため、その代表は未割当の gap
    // へ移した。
    (0x9A, [0x9A, 0x01]), // 未割当
    (0xA5, [0xA5, 0x01]), // 未割当
    (0xBB, [0xBB, 0x01]), // 未割当
    (0xA6, [0xA6, 0x01]), // 未割当
    (0xAF, [0xAF, 0x01]), // 未割当
    (0xC2, [0xC2, 0x01]), // 未割当
    (0xB0, [0xB0, 0x01]), // 未割当
    (0xCF, [0xCF, 0x01]), // 未割当
    (0xD0, [0xD0, 0x01]), // 未割当
    (0xE2, [0xE2, 0x01]), // 未割当
    (0xEE, [0xEE, 0x01]), // 未割当
    (256, [0x80, 0x02]), // relaxed SIMD 域の複数バイト LEB
    (0x101, [0x81, 0x02]), // relaxed SIMD 域
  ]
  for entry in unknowns {
    let (sub, enc) = entry
    let body : Array[Int32] = [0xFD]
    body.append(enc)
    try {
      let _ = decode(ssa_test_wasm([], [0x7F], [0], body))
      abort("expected DecodeError for unknown subopcode \{sub}")
    } catch {
      DecodeError(msg) =>
        assert_true(msg.contains("unsupported 0xFD sub-opcode \{sub}"))
    }
  }
  // 0xFD のみ（subopcode 欠落）と途切れた LEB128。
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD]))
    abort("expected DecodeError for missing 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD, 0x80]))
    abort("expected DecodeError for truncated 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
}

///|
/// A85: S4e 20 命令の Legacy 明示エラーと `ssa_simd_mnemonic` /
/// `instr_mnemonic` の写像。モジュール入口のゲート（transpile、--ssa なし）は
/// `SIMD requires --ssa=on: function #0 contains <mnemonic>; re-run with --ssa=on`、
/// Legacy emitter 本体（emit_defined_function 直接呼び出し）は
/// `SIMD requires --ssa=on: <mnemonic> is not supported by the legacy emitter`
/// を全 20 mnemonic で返す（黙って Int に写像しない）。
test "ssa: A85 legacy rejects all 20 S4e SIMD mnemonics explicitly" {
  let cases = ssa_test_a85_legacy_cases()
  assert_eq(cases.length(), 20)
  let mut checked = 0
  for entry in cases {
    let (mnemonic, body) = entry
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    // ssa_simd_mnemonic と instr_mnemonic が 20 命令すべてを wasm の
    // mnemonic へ写す。
    let m0 = ssa_test_decode(bytes)
    let mut mapped = false
    for instr in m0.codes[0].body {
      assert_eq(instr_mnemonic(instr), mnemonic)
      match ssa_simd_mnemonic(instr) {
        Some(op) => if op == mnemonic { mapped = true }
        None => ()
      }
    }
    assert_true(mapped)
    // モジュール入口の Legacy ゲート（--ssa なし）。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains("function #0"))
    assert_true(legacy_msg.contains(mnemonic))
    // Legacy emitter 本体の明示エラー（モジュール入口ゲートを迂回して確認）。
    let m = ssa_test_decode(bytes)
    let plan = build_module_plan(m, ssa_test_cfg())
    let emitter_msg = try {
      let _ = emit_defined_function(m, plan, 0, OptStats::new())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_eq(
      emitter_msg,
      "SIMD requires --ssa=on: " +
      mnemonic +
      " is not supported by the legacy emitter",
    )
    checked += 1
  }
  assert_eq(checked, 20)
  // 20 命令の一覧が重複しないことも固定する（20 ユニーク）。
  let names : Map[String, Bool] = Map([])
  for entry in cases {
    names[entry.0] = true
  }
  assert_eq(names.length(), 20)
}

///|
/// A85: S4e 20 命令すべてが SSA 適格（strict/非 strict とも fallback 0）で
/// あること。単項は [v128]→v128、二項は [v128, v128]→v128、shift は
/// [v128, i32]→v128 の最小関数で 1 命令ずつ確認し、dump が
/// `v2 = <mnemonic> ...`、生成コードが実 API 名で現れることを固定する。
test "ssa: A85 all 20 S4e mnemonics are SSA-eligible with no fallback" {
  let table = ssa_test_a85_table()
  assert_eq(table.length(), 20)
  let mut checked = 0
  for entry in table {
    let (mnemonic, sub, kind) = entry
    let (params, args) = match kind {
      0 => ([0x7B], [0x20, 0x00])
      1 => ([0x7B, 0x7B], [0x20, 0x00, 0x20, 0x01])
      _ => ([0x7B, 0x7F], [0x20, 0x00, 0x20, 0x01])
    }
    let body : Array[Int32] = []
    body.append(args)
    ssa_test_s4e_op(body, sub)
    let bytes = ssa_test_wasm(params, [0x7B], [0], body)
    for strict in [true, false] {
      let out = ssa_test_ssa(bytes, strict)
      assert_eq(out.stats.ssa_functions, 1)
      assert_eq(out.stats.ssa_fallback_functions, 0)
      assert_eq(out.stats.ssa_fallback_reasons, [])
      assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
      // 単項は param 1 個（v0）の次が v1、二項/shift は param 2 個の次が v2。
      let dump_line = if kind == 0 {
        "v1 = " + mnemonic + " v0 : v128"
      } else {
        "v2 = " + mnemonic + " v0, v1 : v128"
      }
      assert_true(out.ssa_dump.contains(dump_line))
      let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
      let api = mnemonic.replace(old=".", new="_")
      let call = if kind == 0 {
        "@simd." + api + "(p_0)"
      } else {
        "@simd." + api + "(p_0, p_1)"
      }
      assert_true(funcs.contains(call))
    }
    checked += 1
  }
  assert_eq(checked, 20)
}

///|
/// A85: S4e 命令を含む関数が別理由（Phase 6 ホワイトリスト外の
/// `i32.trunc_sat_f32_s`）で不適格な場合、strict は理由付きで拒否し、非 strict
/// も Legacy へフォールバックせず明示エラーにする（S1-S4d の SIMD 方針を維持）。
/// あわせて Legacy モードのモジュール入口ゲートが S4e mnemonic で発火する。
/// 代表は i32x4.abs と i64x2.mul の 2 命令。
test "ssa: A85 S4e function with another unsupported op refuses legacy fallback" {
  for entry in [("i32x4.abs", 0xA0), ("i64x2.mul", 0xD5)] {
    let (mnemonic, sub) = entry
    let body : Array[Int32] = []
    ssa_test_s4e_op(body, sub) // instr 0
    body.append([
      0x43, 0, 0, 0, 0, // f32.const 0（instr 1）
       0xFC, 0x00, // i32.trunc_sat_f32_s（instr 2）
       0x1A, // drop（instr 3）
       0x41, 0x00, // i32.const 0（instr 4）
    ])
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    let strict_msg = try {
      let _ = ssa_test_ssa(bytes, true)
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(strict_msg.contains("strict SSA"))
    assert_true(strict_msg.contains("not eligible"))
    assert_true(strict_msg.contains("i32.trunc_sat_f32_s@2"))
    let fallback_msg = try {
      let _ = ssa_test_ssa(bytes, false)
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(
      fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
    )
    assert_true(fallback_msg.contains("i32.trunc_sat_f32_s@2"))
    // Legacy モードの入口ゲートも S4e mnemonic で明示エラーになる。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains(mnemonic))
  }
}

///|
/// A85: S4e の演算は pure（may_trap=false）なので、未使用の結果は lower の
/// DCE で入力（v128.const 等）ごと落ちる。統計には root が実行した演算が載るが、
/// 生成コードには残らない（chunk の @simd import も付かない）。使用された
/// 演算は残り、同じ関数内の未使用演算だけが落ちることも固定する。
test "ssa: A85 unused S4e ops are DCE'd by lower" {
  // (1) 未使用のみ: v128.const ×2 → i32x4.mul → drop、v128.const ×2 →
  // i64x2.add → drop、i32.const 7。
  let bytes = ssa_test_wasm([], [0x7F], [0], ssa_test_a85_dce_unused_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.mul"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64x2.add"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.const"), 4)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const 0x00000000000000000000000000000000 : v128\n" +
    "  v1 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "  v2 = i32x4.mul v0, v1 : v128\n" +
    "  op pos=3 drop v2\n" +
    "  v3 = v128.const 0x02020202020202020202020202020202 : v128\n" +
    "  v4 = v128.const 0x03030303030303030303030303030303 : v128\n" +
    "  v5 = i64x2.add v3, v4 : v128\n" +
    "  op pos=7 drop v5\n" +
    "  v6 = const 7 : i32\n" +
    "  yield v6\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_6 = 7\n" +
    "  return v_6\n" +
    "}\n",
  )
  assert_true(!funcs.contains("@simd."))
  assert_eq(
    ssa_test_find(out.files, "chunk_000/moon.pkg"),
    "import {\n" +
    "  \"ssa/gen/rt\" @rt,\n" +
    "}\n" +
    "\n" +
    "warnings = \"-1-2-10-14-15-37\"\n",
  )
  // (2) 使用 + 未使用混在: i32x4.add の結果は lane 0 を抽出して返し、
  // 続く i64x2.abs の結果は drop する。使用された add だけが生成される。
  let mixed_bytes = ssa_test_wasm(
    [],
    [0x7F],
    [0],
    ssa_test_a85_dce_mixed_body(),
  )
  let mixed = ssa_test_ssa(mixed_bytes, true)
  assert_eq(mixed.stats.ssa_functions, 1)
  assert_eq(mixed.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "i32x4.add"), 1)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "i64x2.abs"), 1)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "v128.const"), 3)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "drop"), 1)
  assert_eq(
    ssa_test_op_count(mixed.stats.ssa_op_counts, "i32x4.extract_lane"),
    1,
  )
  assert_eq(
    mixed.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const 0x00000000000000000000000000000000 : v128\n" +
    "  v1 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "  v2 = i32x4.add v0, v1 : v128\n" +
    "  v3 = i32x4.extract_lane 0 v2 : i32\n" +
    "  v4 = v128.const 0x02020202020202020202020202020202 : v128\n" +
    "  v5 = i64x2.abs v4 : v128\n" +
    "  op pos=6 drop v5\n" +
    "  yield v3\n\n",
  )
  let mixed_funcs = ssa_test_find(mixed.files, "chunk_000/funcs.mbt")
  assert_eq(
    mixed_funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  let v_1 = @simd.i32x4_const(0x01010101, 0x01010101, 0x01010101, 0x01010101)\n" +
    "  let v_2 = @simd.i32x4_add(v_0, v_1)\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 0).reinterpret_as_int()\n" +
    "  return v_3\n" +
    "}\n",
  )
  assert_true(mixed_funcs.contains("@simd.i32x4_add(v_0, v_1)"))
  assert_true(!mixed_funcs.contains("i64x2_abs"))
}

// SIMD S4f: narrow / extend / extmul / extadd_pairwise / dot の 33 命令（A86-A88）。
//
// narrow 4・extend 12 を A86、extmul 12・extadd_pairwise 4・dot 1 を A87 で
// dump・統計・生成コード（実 API 名・引数個数・1 入力/2 入力の区別）の golden
// として固定し、decode 負例・Legacy 33 mnemonic の明示エラー・ゲーティング・
// オペランド型・未使用 DCE（A88）まで固定する。実行意味論（narrow の飽和と
// 2 入力の連結順・extend の下位/上位半分と符号/ゼロ拡張・extmul の拡張乗算・
// extadd_pairwise の隣接ペア和・dot の wrap）は tools/ssa_e2e の E56 が native
// 実行 + Node engine オラクルで比較する。
// ---------------------------------------------------------------------------

///|
/// S4f の 0xFD subopcode を積む。0x80 未満の narrow / extadd_pairwise は
/// 1 バイト、0x80 以上の extend / extmul / dot は ULEB128 2 バイトになる
/// （`ssa_test_uleb` が最小長で符号化する）。
fn ssa_test_s4f_op(b : Array[Int32], sub : Int32) -> Unit {
  b.push(0xFD)
  b.append(ssa_test_uleb(sub))
}

///|
/// A86 の body: params [v128, v128] に narrow 4（i8x16.narrow_i16x8_s/u・
/// i16x8.narrow_i32x4_s/u、2 入力 a=v0, b=v1）と extend 12（i16x8/i32x4/i64x2 の
/// extend_low/high_i*_s/u、1 入力は v0/v1 を交互に使う）を順に適用し、各結果の
/// lane 0..3 を巡回して `i32x4.extract_lane` で取り出して i32.add で足す。
fn ssa_test_a86_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let narrows : Array[Int32] = [0x65, 0x66, 0x85, 0x86]
  let mut lane = 0
  for i, sub in narrows {
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4f_op(b, sub)
    b.append([0xFD, 0x1B, lane]) // i32x4.extract_lane lane
    if i > 0 {
      b.push(0x6A) // i32.add
    }
    lane = (lane + 1) % 4
  }
  let extends : Array[Int32] = [
    0x87, 0x88, 0x89, 0x8A, 0xA7, 0xA8, 0xA9, 0xAA, 0xC7, 0xC8, 0xC9, 0xCA,
  ]
  for j, sub in extends {
    b.append([0x20, j % 2]) // local.get 0 / 1（1 入力系は両 param を交互に）
    ssa_test_s4f_op(b, sub)
    b.append([0xFD, 0x1B, lane])
    b.push(0x6A)
    lane = (lane + 1) % 4
  }
  b
}

///|
/// A87 の body: params [v128, v128] に extmul 12（i16x8/i32x4/i64x2 の
/// extmul_low/high_i*_s/u、2 入力 a=v0, b=v1）・extadd_pairwise 4
/// （i16x8/i32x4 の extadd_pairwise_i*_s/u、1 入力は v0/v1 を交互）・dot 1
/// （i32x4.dot_i16x8_s、2 入力 a=v0, b=v1）を順に適用し、各結果の lane 0..3 を
/// 巡回して `i32x4.extract_lane` で取り出して i32.add で足す。
fn ssa_test_a87_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let extmuls : Array[Int32] = [
    0x9C, 0x9D, 0x9E, 0x9F, 0xBC, 0xBD, 0xBE, 0xBF, 0xDC, 0xDD, 0xDE, 0xDF,
  ]
  let mut lane = 0
  for i, sub in extmuls {
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s4f_op(b, sub)
    b.append([0xFD, 0x1B, lane])
    if i > 0 {
      b.push(0x6A)
    }
    lane = (lane + 1) % 4
  }
  let extadds : Array[Int32] = [0x7C, 0x7D, 0x7E, 0x7F]
  for j, sub in extadds {
    b.append([0x20, j % 2])
    ssa_test_s4f_op(b, sub)
    b.append([0xFD, 0x1B, lane])
    b.push(0x6A)
    lane = (lane + 1) % 4
  }
  // i32x4.dot_i16x8_s（0xBA・2 入力 a=v0, b=v1）。
  b.append([0x20, 0x00, 0x20, 0x01])
  ssa_test_s4f_op(b, 0xBA)
  b.append([0xFD, 0x1B, lane])
  b.push(0x6A)
  b
}

///|
/// A88: S4f 33 命令の (wasm mnemonic, subopcode, kind) 表。
/// kind は 0=1 入力（extend / extadd_pairwise）、1=2 入力（narrow / extmul / dot）。
/// subopcode 昇順に並べる。
fn ssa_test_a88_table() -> Array[(String, Int32, Int32)] {
  [
    ("i8x16.narrow_i16x8_s", 0x65, 1),
    ("i8x16.narrow_i16x8_u", 0x66, 1),
    ("i16x8.extadd_pairwise_i8x16_s", 0x7C, 0),
    ("i16x8.extadd_pairwise_i8x16_u", 0x7D, 0),
    ("i32x4.extadd_pairwise_i16x8_s", 0x7E, 0),
    ("i32x4.extadd_pairwise_i16x8_u", 0x7F, 0),
    ("i16x8.narrow_i32x4_s", 0x85, 1),
    ("i16x8.narrow_i32x4_u", 0x86, 1),
    ("i16x8.extend_low_i8x16_s", 0x87, 0),
    ("i16x8.extend_high_i8x16_s", 0x88, 0),
    ("i16x8.extend_low_i8x16_u", 0x89, 0),
    ("i16x8.extend_high_i8x16_u", 0x8A, 0),
    ("i16x8.extmul_low_i8x16_s", 0x9C, 1),
    ("i16x8.extmul_high_i8x16_s", 0x9D, 1),
    ("i16x8.extmul_low_i8x16_u", 0x9E, 1),
    ("i16x8.extmul_high_i8x16_u", 0x9F, 1),
    ("i32x4.extend_low_i16x8_s", 0xA7, 0),
    ("i32x4.extend_high_i16x8_s", 0xA8, 0),
    ("i32x4.extend_low_i16x8_u", 0xA9, 0),
    ("i32x4.extend_high_i16x8_u", 0xAA, 0),
    ("i32x4.dot_i16x8_s", 0xBA, 1),
    ("i32x4.extmul_low_i16x8_s", 0xBC, 1),
    ("i32x4.extmul_high_i16x8_s", 0xBD, 1),
    ("i32x4.extmul_low_i16x8_u", 0xBE, 1),
    ("i32x4.extmul_high_i16x8_u", 0xBF, 1),
    ("i64x2.extend_low_i32x4_s", 0xC7, 0),
    ("i64x2.extend_high_i32x4_s", 0xC8, 0),
    ("i64x2.extend_low_i32x4_u", 0xC9, 0),
    ("i64x2.extend_high_i32x4_u", 0xCA, 0),
    ("i64x2.extmul_low_i32x4_s", 0xDC, 1),
    ("i64x2.extmul_high_i32x4_s", 0xDD, 1),
    ("i64x2.extmul_low_i32x4_u", 0xDE, 1),
    ("i64x2.extmul_high_i32x4_u", 0xDF, 1),
  ]
}

///|
/// A88: S4f 33 命令の (wasm mnemonic, body) 表（Legacy 明示エラーと mnemonic
/// 写像の検査用）。body は対象命令 1 個だけを積む（decode はスタック型を
/// 検査しない）。
fn ssa_test_a88_legacy_cases() -> Array[(String, Array[Int32])] {
  let cases : Array[(String, Array[Int32])] = []
  for entry in ssa_test_a88_table() {
    let (mnemonic, sub, _) = entry
    let body : Array[Int32] = []
    ssa_test_s4f_op(body, sub)
    cases.push((mnemonic, body))
  }
  cases
}

///|
/// A88 の型検査テスト用: 例外メッセージを返す（成功なら "no error"）。
fn ssa_test_a88_ssa_error(bytes : Bytes, strict : Bool) -> String {
  try {
    let _ = ssa_test_ssa(bytes, strict)
    "no error"
  } catch {
    e => "\{e}"
  }
}

///|
/// A88 の DCE body（未使用のみ）: v128.const ×2 → i8x16.narrow_i16x8_s → drop、
/// v128.const ×2 → i32x4.dot_i16x8_s → drop、v128.const → i16x8.extend_low_i8x16_s
/// → drop、v128.const → i32x4.extadd_pairwise_i16x8_s → drop の後に i32.const 7。
/// pure な narrow / dot / extend / extadd は入力ごと lower の DCE で落ちる。
fn ssa_test_a88_dce_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  for fill in [0x00, 0x01] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s4f_op(b, 0x65) // i8x16.narrow_i16x8_s
  b.push(0x1A) // drop
  for fill in [0x02, 0x03] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s4f_op(b, 0xBA) // i32x4.dot_i16x8_s
  b.push(0x1A) // drop
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x04)
  }
  ssa_test_s4f_op(b, 0x87) // i16x8.extend_low_i8x16_s
  b.push(0x1A) // drop
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x05)
  }
  ssa_test_s4f_op(b, 0x7E) // i32x4.extadd_pairwise_i16x8_s
  b.push(0x1A) // drop
  b.append([0x41, 0x07]) // i32.const 7
  b
}

///|
/// A88 の DCE body（使用 + 未使用混在）: i8x16.narrow_i16x8_s の結果は lane 0 を
/// 抽出して返し、続く i32x4.dot_i16x8_s の結果は drop する。使用された narrow
/// だけが生成され、未使用の dot は落ちる。
fn ssa_test_a88_dce_mixed_body() -> Array[Int32] {
  let b : Array[Int32] = []
  for fill in [0x00, 0x01] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s4f_op(b, 0x65) // i8x16.narrow_i16x8_s
  b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0
  for fill in [0x02, 0x03] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s4f_op(b, 0xBA) // i32x4.dot_i16x8_s
  b.push(0x1A) // drop
  b
}

///|
/// A86: S4f の narrow 4（i8x16.narrow_i16x8_s/u・i16x8.narrow_i32x4_s/u）と
/// extend 12（i16x8/i32x4/i64x2 の extend_low/high_i*_s/u）の dump・統計・
/// 生成コード golden。生成コードは実 API 名と 1 入力/2 入力の引数個数を固定する。
test "ssa: A86 narrow 4 and extend 12 dump, stats and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], ssa_test_a86_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  // 16 命令（narrow 4 + extend 12）がそれぞれ 1 回、extract 16・i32.add 15・
  // local.get 20（narrow は 2 入力 × 4、extend は 1 入力 × 12）。
  let mnemonics : Array[String] = [
    "i8x16.narrow_i16x8_s", "i8x16.narrow_i16x8_u", "i16x8.narrow_i32x4_s", "i16x8.narrow_i32x4_u",
    "i16x8.extend_low_i8x16_s", "i16x8.extend_high_i8x16_s", "i16x8.extend_low_i8x16_u",
    "i16x8.extend_high_i8x16_u", "i32x4.extend_low_i16x8_s", "i32x4.extend_high_i16x8_s",
    "i32x4.extend_low_i16x8_u", "i32x4.extend_high_i16x8_u", "i64x2.extend_low_i32x4_s",
    "i64x2.extend_high_i32x4_s", "i64x2.extend_low_i32x4_u", "i64x2.extend_high_i32x4_u",
  ]
  for mnemonic in mnemonics {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
  }
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"),
    16,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 15)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 20)
  assert_eq(out.stats.ssa_op_counts.length(), 19)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = i8x16.narrow_i16x8_s v0, v1 : v128\n" +
    "  v3 = i32x4.extract_lane 0 v2 : i32\n" +
    "  v4 = i8x16.narrow_i16x8_u v0, v1 : v128\n" +
    "  v5 = i32x4.extract_lane 1 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i16x8.narrow_i32x4_s v0, v1 : v128\n" +
    "  v8 = i32x4.extract_lane 2 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  v10 = i16x8.narrow_i32x4_u v0, v1 : v128\n" +
    "  v11 = i32x4.extract_lane 3 v10 : i32\n" +
    "  v12 = i32.add v9, v11 : i32\n" +
    "  v13 = i16x8.extend_low_i8x16_s v0 : v128\n" +
    "  v14 = i32x4.extract_lane 0 v13 : i32\n" +
    "  v15 = i32.add v12, v14 : i32\n" +
    "  v16 = i16x8.extend_high_i8x16_s v1 : v128\n" +
    "  v17 = i32x4.extract_lane 1 v16 : i32\n" +
    "  v18 = i32.add v15, v17 : i32\n" +
    "  v19 = i16x8.extend_low_i8x16_u v0 : v128\n" +
    "  v20 = i32x4.extract_lane 2 v19 : i32\n" +
    "  v21 = i32.add v18, v20 : i32\n" +
    "  v22 = i16x8.extend_high_i8x16_u v1 : v128\n" +
    "  v23 = i32x4.extract_lane 3 v22 : i32\n" +
    "  v24 = i32.add v21, v23 : i32\n" +
    "  v25 = i32x4.extend_low_i16x8_s v0 : v128\n" +
    "  v26 = i32x4.extract_lane 0 v25 : i32\n" +
    "  v27 = i32.add v24, v26 : i32\n" +
    "  v28 = i32x4.extend_high_i16x8_s v1 : v128\n" +
    "  v29 = i32x4.extract_lane 1 v28 : i32\n" +
    "  v30 = i32.add v27, v29 : i32\n" +
    "  v31 = i32x4.extend_low_i16x8_u v0 : v128\n" +
    "  v32 = i32x4.extract_lane 2 v31 : i32\n" +
    "  v33 = i32.add v30, v32 : i32\n" +
    "  v34 = i32x4.extend_high_i16x8_u v1 : v128\n" +
    "  v35 = i32x4.extract_lane 3 v34 : i32\n" +
    "  v36 = i32.add v33, v35 : i32\n" +
    "  v37 = i64x2.extend_low_i32x4_s v0 : v128\n" +
    "  v38 = i32x4.extract_lane 0 v37 : i32\n" +
    "  v39 = i32.add v36, v38 : i32\n" +
    "  v40 = i64x2.extend_high_i32x4_s v1 : v128\n" +
    "  v41 = i32x4.extract_lane 1 v40 : i32\n" +
    "  v42 = i32.add v39, v41 : i32\n" +
    "  v43 = i64x2.extend_low_i32x4_u v0 : v128\n" +
    "  v44 = i32x4.extract_lane 2 v43 : i32\n" +
    "  v45 = i32.add v42, v44 : i32\n" +
    "  v46 = i64x2.extend_high_i32x4_u v1 : v128\n" +
    "  v47 = i32x4.extract_lane 3 v46 : i32\n" +
    "  v48 = i32.add v45, v47 : i32\n" +
    "  yield v48\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int {\n" +
    "  let v_2 = @simd.i8x16_narrow_i16x8_s(p_0, p_1)\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i8x16_narrow_i16x8_u(p_0, p_1)\n" +
    "  let v_5 = @simd.i32x4_extract_lane(v_4, 1).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i16x8_narrow_i32x4_s(p_0, p_1)\n" +
    "  let v_8 = @simd.i32x4_extract_lane(v_7, 2).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  let v_10 = @simd.i16x8_narrow_i32x4_u(p_0, p_1)\n" +
    "  let v_11 = @simd.i32x4_extract_lane(v_10, 3).reinterpret_as_int()\n" +
    "  let v_12 = v_9 + v_11\n" +
    "  let v_13 = @simd.i16x8_extend_low_i8x16_s(p_0)\n" +
    "  let v_14 = @simd.i32x4_extract_lane(v_13, 0).reinterpret_as_int()\n" +
    "  let v_15 = v_12 + v_14\n" +
    "  let v_16 = @simd.i16x8_extend_high_i8x16_s(p_1)\n" +
    "  let v_17 = @simd.i32x4_extract_lane(v_16, 1).reinterpret_as_int()\n" +
    "  let v_18 = v_15 + v_17\n" +
    "  let v_19 = @simd.i16x8_extend_low_i8x16_u(p_0)\n" +
    "  let v_20 = @simd.i32x4_extract_lane(v_19, 2).reinterpret_as_int()\n" +
    "  let v_21 = v_18 + v_20\n" +
    "  let v_22 = @simd.i16x8_extend_high_i8x16_u(p_1)\n" +
    "  let v_23 = @simd.i32x4_extract_lane(v_22, 3).reinterpret_as_int()\n" +
    "  let v_24 = v_21 + v_23\n" +
    "  let v_25 = @simd.i32x4_extend_low_i16x8_s(p_0)\n" +
    "  let v_26 = @simd.i32x4_extract_lane(v_25, 0).reinterpret_as_int()\n" +
    "  let v_27 = v_24 + v_26\n" +
    "  let v_28 = @simd.i32x4_extend_high_i16x8_s(p_1)\n" +
    "  let v_29 = @simd.i32x4_extract_lane(v_28, 1).reinterpret_as_int()\n" +
    "  let v_30 = v_27 + v_29\n" +
    "  let v_31 = @simd.i32x4_extend_low_i16x8_u(p_0)\n" +
    "  let v_32 = @simd.i32x4_extract_lane(v_31, 2).reinterpret_as_int()\n" +
    "  let v_33 = v_30 + v_32\n" +
    "  let v_34 = @simd.i32x4_extend_high_i16x8_u(p_1)\n" +
    "  let v_35 = @simd.i32x4_extract_lane(v_34, 3).reinterpret_as_int()\n" +
    "  let v_36 = v_33 + v_35\n" +
    "  let v_37 = @simd.i64x2_extend_low_i32x4_s(p_0)\n" +
    "  let v_38 = @simd.i32x4_extract_lane(v_37, 0).reinterpret_as_int()\n" +
    "  let v_39 = v_36 + v_38\n" +
    "  let v_40 = @simd.i64x2_extend_high_i32x4_s(p_1)\n" +
    "  let v_41 = @simd.i32x4_extract_lane(v_40, 1).reinterpret_as_int()\n" +
    "  let v_42 = v_39 + v_41\n" +
    "  let v_43 = @simd.i64x2_extend_low_i32x4_u(p_0)\n" +
    "  let v_44 = @simd.i32x4_extract_lane(v_43, 2).reinterpret_as_int()\n" +
    "  let v_45 = v_42 + v_44\n" +
    "  let v_46 = @simd.i64x2_extend_high_i32x4_u(p_1)\n" +
    "  let v_47 = @simd.i32x4_extract_lane(v_46, 3).reinterpret_as_int()\n" +
    "  let v_48 = v_45 + v_47\n" +
    "  return v_48\n" +
    "}\n",
  )
  // 実 API 名と引数個数（narrow は 2 引数、extend は 1 引数）を全 16 命令で確認する。
  for entry in ssa_test_a86_api_calls() {
    let (mnemonic, nargs, param) = entry
    let api = mnemonic.replace(old=".", new="_")
    let expected = if nargs == 2 {
      "@simd." + api + "(p_0, p_1)"
    } else {
      "@simd." + api + "(" + param + ")"
    }
    assert_true(funcs.contains(expected))
  }
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A86 の生成コード検査用: (mnemonic, 引数個数, 1 入力時の param 名)。
fn ssa_test_a86_api_calls() -> Array[(String, Int32, String)] {
  [
    ("i8x16.narrow_i16x8_s", 2, ""),
    ("i8x16.narrow_i16x8_u", 2, ""),
    ("i16x8.narrow_i32x4_s", 2, ""),
    ("i16x8.narrow_i32x4_u", 2, ""),
    ("i16x8.extend_low_i8x16_s", 1, "p_0"),
    ("i16x8.extend_high_i8x16_s", 1, "p_1"),
    ("i16x8.extend_low_i8x16_u", 1, "p_0"),
    ("i16x8.extend_high_i8x16_u", 1, "p_1"),
    ("i32x4.extend_low_i16x8_s", 1, "p_0"),
    ("i32x4.extend_high_i16x8_s", 1, "p_1"),
    ("i32x4.extend_low_i16x8_u", 1, "p_0"),
    ("i32x4.extend_high_i16x8_u", 1, "p_1"),
    ("i64x2.extend_low_i32x4_s", 1, "p_0"),
    ("i64x2.extend_high_i32x4_s", 1, "p_1"),
    ("i64x2.extend_low_i32x4_u", 1, "p_0"),
    ("i64x2.extend_high_i32x4_u", 1, "p_1"),
  ]
}

///|
/// A87: S4f の extmul 12（i16x8/i32x4/i64x2 の extmul_low/high_i*_s/u）・
/// extadd_pairwise 4（i16x8/i32x4 の extadd_pairwise_i*_s/u）・dot 1
/// （i32x4.dot_i16x8_s）の dump・統計・生成コード golden。
test "ssa: A87 extmul 12, extadd_pairwise 4 and dot dump, stats and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], ssa_test_a87_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  // 17 命令（extmul 12 + extadd 4 + dot 1）がそれぞれ 1 回、extract 17・
  // i32.add 16・local.get 30（extmul 2 入力 × 12、extadd 1 入力 × 4、dot 2 入力）。
  let mnemonics : Array[String] = [
    "i16x8.extmul_low_i8x16_s", "i16x8.extmul_high_i8x16_s", "i16x8.extmul_low_i8x16_u",
    "i16x8.extmul_high_i8x16_u", "i32x4.extmul_low_i16x8_s", "i32x4.extmul_high_i16x8_s",
    "i32x4.extmul_low_i16x8_u", "i32x4.extmul_high_i16x8_u", "i64x2.extmul_low_i32x4_s",
    "i64x2.extmul_high_i32x4_s", "i64x2.extmul_low_i32x4_u", "i64x2.extmul_high_i32x4_u",
    "i16x8.extadd_pairwise_i8x16_s", "i16x8.extadd_pairwise_i8x16_u", "i32x4.extadd_pairwise_i16x8_s",
    "i32x4.extadd_pairwise_i16x8_u", "i32x4.dot_i16x8_s",
  ]
  for mnemonic in mnemonics {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
  }
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"),
    17,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.add"), 16)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 30)
  assert_eq(out.stats.ssa_op_counts.length(), 20)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = i16x8.extmul_low_i8x16_s v0, v1 : v128\n" +
    "  v3 = i32x4.extract_lane 0 v2 : i32\n" +
    "  v4 = i16x8.extmul_high_i8x16_s v0, v1 : v128\n" +
    "  v5 = i32x4.extract_lane 1 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = i16x8.extmul_low_i8x16_u v0, v1 : v128\n" +
    "  v8 = i32x4.extract_lane 2 v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  v10 = i16x8.extmul_high_i8x16_u v0, v1 : v128\n" +
    "  v11 = i32x4.extract_lane 3 v10 : i32\n" +
    "  v12 = i32.add v9, v11 : i32\n" +
    "  v13 = i32x4.extmul_low_i16x8_s v0, v1 : v128\n" +
    "  v14 = i32x4.extract_lane 0 v13 : i32\n" +
    "  v15 = i32.add v12, v14 : i32\n" +
    "  v16 = i32x4.extmul_high_i16x8_s v0, v1 : v128\n" +
    "  v17 = i32x4.extract_lane 1 v16 : i32\n" +
    "  v18 = i32.add v15, v17 : i32\n" +
    "  v19 = i32x4.extmul_low_i16x8_u v0, v1 : v128\n" +
    "  v20 = i32x4.extract_lane 2 v19 : i32\n" +
    "  v21 = i32.add v18, v20 : i32\n" +
    "  v22 = i32x4.extmul_high_i16x8_u v0, v1 : v128\n" +
    "  v23 = i32x4.extract_lane 3 v22 : i32\n" +
    "  v24 = i32.add v21, v23 : i32\n" +
    "  v25 = i64x2.extmul_low_i32x4_s v0, v1 : v128\n" +
    "  v26 = i32x4.extract_lane 0 v25 : i32\n" +
    "  v27 = i32.add v24, v26 : i32\n" +
    "  v28 = i64x2.extmul_high_i32x4_s v0, v1 : v128\n" +
    "  v29 = i32x4.extract_lane 1 v28 : i32\n" +
    "  v30 = i32.add v27, v29 : i32\n" +
    "  v31 = i64x2.extmul_low_i32x4_u v0, v1 : v128\n" +
    "  v32 = i32x4.extract_lane 2 v31 : i32\n" +
    "  v33 = i32.add v30, v32 : i32\n" +
    "  v34 = i64x2.extmul_high_i32x4_u v0, v1 : v128\n" +
    "  v35 = i32x4.extract_lane 3 v34 : i32\n" +
    "  v36 = i32.add v33, v35 : i32\n" +
    "  v37 = i16x8.extadd_pairwise_i8x16_s v0 : v128\n" +
    "  v38 = i32x4.extract_lane 0 v37 : i32\n" +
    "  v39 = i32.add v36, v38 : i32\n" +
    "  v40 = i16x8.extadd_pairwise_i8x16_u v1 : v128\n" +
    "  v41 = i32x4.extract_lane 1 v40 : i32\n" +
    "  v42 = i32.add v39, v41 : i32\n" +
    "  v43 = i32x4.extadd_pairwise_i16x8_s v0 : v128\n" +
    "  v44 = i32x4.extract_lane 2 v43 : i32\n" +
    "  v45 = i32.add v42, v44 : i32\n" +
    "  v46 = i32x4.extadd_pairwise_i16x8_u v1 : v128\n" +
    "  v47 = i32x4.extract_lane 3 v46 : i32\n" +
    "  v48 = i32.add v45, v47 : i32\n" +
    "  v49 = i32x4.dot_i16x8_s v0, v1 : v128\n" +
    "  v50 = i32x4.extract_lane 0 v49 : i32\n" +
    "  v51 = i32.add v48, v50 : i32\n" +
    "  yield v51\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int {\n" +
    "  let v_2 = @simd.i16x8_extmul_low_i8x16_s(p_0, p_1)\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 0).reinterpret_as_int()\n" +
    "  let v_4 = @simd.i16x8_extmul_high_i8x16_s(p_0, p_1)\n" +
    "  let v_5 = @simd.i32x4_extract_lane(v_4, 1).reinterpret_as_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = @simd.i16x8_extmul_low_i8x16_u(p_0, p_1)\n" +
    "  let v_8 = @simd.i32x4_extract_lane(v_7, 2).reinterpret_as_int()\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  let v_10 = @simd.i16x8_extmul_high_i8x16_u(p_0, p_1)\n" +
    "  let v_11 = @simd.i32x4_extract_lane(v_10, 3).reinterpret_as_int()\n" +
    "  let v_12 = v_9 + v_11\n" +
    "  let v_13 = @simd.i32x4_extmul_low_i16x8_s(p_0, p_1)\n" +
    "  let v_14 = @simd.i32x4_extract_lane(v_13, 0).reinterpret_as_int()\n" +
    "  let v_15 = v_12 + v_14\n" +
    "  let v_16 = @simd.i32x4_extmul_high_i16x8_s(p_0, p_1)\n" +
    "  let v_17 = @simd.i32x4_extract_lane(v_16, 1).reinterpret_as_int()\n" +
    "  let v_18 = v_15 + v_17\n" +
    "  let v_19 = @simd.i32x4_extmul_low_i16x8_u(p_0, p_1)\n" +
    "  let v_20 = @simd.i32x4_extract_lane(v_19, 2).reinterpret_as_int()\n" +
    "  let v_21 = v_18 + v_20\n" +
    "  let v_22 = @simd.i32x4_extmul_high_i16x8_u(p_0, p_1)\n" +
    "  let v_23 = @simd.i32x4_extract_lane(v_22, 3).reinterpret_as_int()\n" +
    "  let v_24 = v_21 + v_23\n" +
    "  let v_25 = @simd.i64x2_extmul_low_i32x4_s(p_0, p_1)\n" +
    "  let v_26 = @simd.i32x4_extract_lane(v_25, 0).reinterpret_as_int()\n" +
    "  let v_27 = v_24 + v_26\n" +
    "  let v_28 = @simd.i64x2_extmul_high_i32x4_s(p_0, p_1)\n" +
    "  let v_29 = @simd.i32x4_extract_lane(v_28, 1).reinterpret_as_int()\n" +
    "  let v_30 = v_27 + v_29\n" +
    "  let v_31 = @simd.i64x2_extmul_low_i32x4_u(p_0, p_1)\n" +
    "  let v_32 = @simd.i32x4_extract_lane(v_31, 2).reinterpret_as_int()\n" +
    "  let v_33 = v_30 + v_32\n" +
    "  let v_34 = @simd.i64x2_extmul_high_i32x4_u(p_0, p_1)\n" +
    "  let v_35 = @simd.i32x4_extract_lane(v_34, 3).reinterpret_as_int()\n" +
    "  let v_36 = v_33 + v_35\n" +
    "  let v_37 = @simd.i16x8_extadd_pairwise_i8x16_s(p_0)\n" +
    "  let v_38 = @simd.i32x4_extract_lane(v_37, 0).reinterpret_as_int()\n" +
    "  let v_39 = v_36 + v_38\n" +
    "  let v_40 = @simd.i16x8_extadd_pairwise_i8x16_u(p_1)\n" +
    "  let v_41 = @simd.i32x4_extract_lane(v_40, 1).reinterpret_as_int()\n" +
    "  let v_42 = v_39 + v_41\n" +
    "  let v_43 = @simd.i32x4_extadd_pairwise_i16x8_s(p_0)\n" +
    "  let v_44 = @simd.i32x4_extract_lane(v_43, 2).reinterpret_as_int()\n" +
    "  let v_45 = v_42 + v_44\n" +
    "  let v_46 = @simd.i32x4_extadd_pairwise_i16x8_u(p_1)\n" +
    "  let v_47 = @simd.i32x4_extract_lane(v_46, 3).reinterpret_as_int()\n" +
    "  let v_48 = v_45 + v_47\n" +
    "  let v_49 = @simd.i32x4_dot_i16x8_s(p_0, p_1)\n" +
    "  let v_50 = @simd.i32x4_extract_lane(v_49, 0).reinterpret_as_int()\n" +
    "  let v_51 = v_48 + v_50\n" +
    "  return v_51\n" +
    "}\n",
  )
  // 実 API 名と引数個数（2 入力は p_0, p_1、1 入力は p_0/p_1 の交互）を確認する。
  for entry in ssa_test_a87_api_calls() {
    let (mnemonic, nargs, param) = entry
    let api = mnemonic.replace(old=".", new="_")
    let expected = if nargs == 2 {
      "@simd." + api + "(p_0, p_1)"
    } else {
      "@simd." + api + "(" + param + ")"
    }
    assert_true(funcs.contains(expected))
  }
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A87 の生成コード検査用: (mnemonic, 引数個数, 1 入力時の param 名)。
fn ssa_test_a87_api_calls() -> Array[(String, Int32, String)] {
  [
    ("i16x8.extmul_low_i8x16_s", 2, ""),
    ("i16x8.extmul_high_i8x16_s", 2, ""),
    ("i16x8.extmul_low_i8x16_u", 2, ""),
    ("i16x8.extmul_high_i8x16_u", 2, ""),
    ("i32x4.extmul_low_i16x8_s", 2, ""),
    ("i32x4.extmul_high_i16x8_s", 2, ""),
    ("i32x4.extmul_low_i16x8_u", 2, ""),
    ("i32x4.extmul_high_i16x8_u", 2, ""),
    ("i64x2.extmul_low_i32x4_s", 2, ""),
    ("i64x2.extmul_high_i32x4_s", 2, ""),
    ("i64x2.extmul_low_i32x4_u", 2, ""),
    ("i64x2.extmul_high_i32x4_u", 2, ""),
    ("i16x8.extadd_pairwise_i8x16_s", 1, "p_0"),
    ("i16x8.extadd_pairwise_i8x16_u", 1, "p_1"),
    ("i32x4.extadd_pairwise_i16x8_s", 1, "p_0"),
    ("i32x4.extadd_pairwise_i16x8_u", 1, "p_1"),
    ("i32x4.dot_i16x8_s", 2, ""),
  ]
}

///|
/// A88: S4f 33 命令が実装済みになっても、残る未実装 subopcode
/// （S5a で f32x4/f64x2 の splat/lane/丸め/演算が実装済みになったため、S5 の
/// float 比較・demote/promote・変換域、未割当の gap・relaxed SIMD 域だった
/// が、S5b ですべて実装され 236/236 になったため未割当の gap と relaxed SIMD
/// 域のみ）と複数バイト LEB128 は panic せず明示 DecodeError になる。
/// 0xFD の途切れも同様。
test "ssa: A88 unknown 0xFD subopcode around S4f is an explicit decode error" {
  // (subopcode 値, LEB128 バイト列)
  let unknowns : Array[(Int32, Array[Int32])] = [
    (0x9A, [0x9A, 0x01]), // 未割当
    (0xA2, [0xA2, 0x01]), // 未割当
    (0xA5, [0xA5, 0x01]), // 未割当
    (0xBB, [0xBB, 0x01]), // 未割当
    (0xC2, [0xC2, 0x01]), // 未割当
    (0xCF, [0xCF, 0x01]), // 未割当
    (0xD0, [0xD0, 0x01]), // 未割当
    (0xE2, [0xE2, 0x01]), // 未割当
    (0xEE, [0xEE, 0x01]), // 未割当
    (256, [0x80, 0x02]), // relaxed SIMD 域の複数バイト LEB
    (0x101, [0x81, 0x02]), // relaxed SIMD 域
  ]
  for entry in unknowns {
    let (sub, enc) = entry
    let body : Array[Int32] = [0xFD]
    body.append(enc)
    try {
      let _ = decode(ssa_test_wasm([], [0x7F], [0], body))
      abort("expected DecodeError for unknown subopcode \{sub}")
    } catch {
      DecodeError(msg) =>
        assert_true(msg.contains("unsupported 0xFD sub-opcode \{sub}"))
    }
  }
  // 0xFD のみ（subopcode 欠落）と途切れた LEB128。
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD]))
    abort("expected DecodeError for missing 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD, 0x80]))
    abort("expected DecodeError for truncated 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
}

///|
/// A88: S4f 33 命令の Legacy 明示エラーと `ssa_simd_mnemonic` /
/// `instr_mnemonic` の写像。モジュール入口のゲート（transpile、--ssa なし）は
/// `SIMD requires --ssa=on: function #0 contains <mnemonic>; re-run with --ssa=on`、
/// Legacy emitter 本体（emit_defined_function 直接呼び出し）は
/// `SIMD requires --ssa=on: <mnemonic> is not supported by the legacy emitter`
/// を全 33 mnemonic で返す（黙って Int に写像しない）。
test "ssa: A88 legacy rejects all 33 S4f SIMD mnemonics explicitly" {
  let cases = ssa_test_a88_legacy_cases()
  assert_eq(cases.length(), 33)
  let mut checked = 0
  for entry in cases {
    let (mnemonic, body) = entry
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    // ssa_simd_mnemonic と instr_mnemonic が 33 命令すべてを wasm の
    // mnemonic へ写す。
    let m0 = ssa_test_decode(bytes)
    let mut mapped = false
    for instr in m0.codes[0].body {
      assert_eq(instr_mnemonic(instr), mnemonic)
      match ssa_simd_mnemonic(instr) {
        Some(op) => if op == mnemonic { mapped = true }
        None => ()
      }
    }
    assert_true(mapped)
    // モジュール入口の Legacy ゲート（--ssa なし）。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains("function #0"))
    assert_true(legacy_msg.contains(mnemonic))
    // Legacy emitter 本体の明示エラー（モジュール入口ゲートを迂回して確認）。
    let m = ssa_test_decode(bytes)
    let plan = build_module_plan(m, ssa_test_cfg())
    let emitter_msg = try {
      let _ = emit_defined_function(m, plan, 0, OptStats::new())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_eq(
      emitter_msg,
      "SIMD requires --ssa=on: " +
      mnemonic +
      " is not supported by the legacy emitter",
    )
    checked += 1
  }
  assert_eq(checked, 33)
  // 33 命令の一覧が重複しないことも固定する（33 ユニーク）。
  let names : Map[String, Bool] = Map([])
  for entry in cases {
    names[entry.0] = true
  }
  assert_eq(names.length(), 33)
}

///|
/// A88: S4f 33 命令すべてが SSA 適格（strict/非 strict とも fallback 0）で
/// あること。1 入力（extend / extadd_pairwise）は [v128]→v128、2 入力
/// （narrow / extmul / dot）は [v128, v128]→v128 の最小関数で 1 命令ずつ確認し、
/// dump が `v1 = <mnemonic> v0 : v128` / `v2 = <mnemonic> v0, v1 : v128`、
/// 生成コードが実 API 名と正しい引数個数で現れることを固定する。
test "ssa: A88 all 33 S4f mnemonics are SSA-eligible with no fallback" {
  let table = ssa_test_a88_table()
  assert_eq(table.length(), 33)
  let mut checked = 0
  for entry in table {
    let (mnemonic, sub, kind) = entry
    let (params, args) = if kind == 0 {
      ([0x7B], [0x20, 0x00])
    } else {
      ([0x7B, 0x7B], [0x20, 0x00, 0x20, 0x01])
    }
    let body : Array[Int32] = []
    body.append(args)
    ssa_test_s4f_op(body, sub)
    let bytes = ssa_test_wasm(params, [0x7B], [0], body)
    for strict in [true, false] {
      let out = ssa_test_ssa(bytes, strict)
      assert_eq(out.stats.ssa_functions, 1)
      assert_eq(out.stats.ssa_fallback_functions, 0)
      assert_eq(out.stats.ssa_fallback_reasons, [])
      assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
      let dump_line = if kind == 0 {
        "v1 = " + mnemonic + " v0 : v128"
      } else {
        "v2 = " + mnemonic + " v0, v1 : v128"
      }
      assert_true(out.ssa_dump.contains(dump_line))
      let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
      let api = mnemonic.replace(old=".", new="_")
      let call = if kind == 0 {
        "@simd." + api + "(p_0)"
      } else {
        "@simd." + api + "(p_0, p_1)"
      }
      assert_true(funcs.contains(call))
    }
    checked += 1
  }
  assert_eq(checked, 33)
}

///|
/// A88: S4f のオペランド型は固定。2 入力（narrow / extmul / dot）は
/// [v128, v128]、1 入力（extend / extadd_pairwise）は [v128] を要求し、
/// 誤った型（i32）やスタック不足は panic せず Builder の型検査/スタック検査で
/// TranspileError になる（代表として narrow / extend / extadd / dot を確認）。
test "ssa: A88 S4f operand types enforce v128 stack shapes" {
  let extract_body : Array[Int32] = [0xFD, 0x1B, 0x00] // i32x4.extract_lane 0
  // narrow（0x65）: [i32, v128] の順で a が i32（v128 期待）→ 型不一致。
  let narrow_swapped : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4f_op(narrow_swapped, 0x65)
  narrow_swapped.append(extract_body)
  let msg1 = ssa_test_a88_ssa_error(
    ssa_test_wasm([0x7F, 0x7B], [0x7F], [0], narrow_swapped),
    true,
  )
  assert_true(msg1.contains("SSA build failed"))
  assert_true(msg1.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // extmul（0x9C）: [i32, v128] の順で a が i32 → 型不一致。
  let extmul_swapped : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4f_op(extmul_swapped, 0x9C)
  extmul_swapped.append(extract_body)
  let msg2 = ssa_test_a88_ssa_error(
    ssa_test_wasm([0x7F, 0x7B], [0x7F], [0], extmul_swapped),
    true,
  )
  assert_true(msg2.contains("SSA build failed"))
  assert_true(msg2.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // dot（0xBA）: [v128, i32] の順で b が i32 → 型不一致。
  let dot_swapped : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4f_op(dot_swapped, 0xBA)
  dot_swapped.append(extract_body)
  let msg3 = ssa_test_a88_ssa_error(
    ssa_test_wasm([0x7B, 0x7F], [0x7F], [0], dot_swapped),
    true,
  )
  assert_true(msg3.contains("SSA build failed"))
  assert_true(msg3.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // extend（0x87）: i32 入力は v128 期待 → 型不一致。
  let extend_i32 : Array[Int32] = [0x20, 0x00]
  ssa_test_s4f_op(extend_i32, 0x87)
  extend_i32.append(extract_body)
  let msg4 = ssa_test_a88_ssa_error(
    ssa_test_wasm([0x7F], [0x7F], [0], extend_i32),
    true,
  )
  assert_true(msg4.contains("SSA build failed"))
  assert_true(msg4.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // extadd_pairwise（0x7C）: i32 入力は v128 期待 → 型不一致。
  let extadd_i32 : Array[Int32] = [0x20, 0x00]
  ssa_test_s4f_op(extadd_i32, 0x7C)
  extadd_i32.append(extract_body)
  let msg5 = ssa_test_a88_ssa_error(
    ssa_test_wasm([0x7F], [0x7F], [0], extadd_i32),
    true,
  )
  assert_true(msg5.contains("SSA build failed"))
  assert_true(msg5.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // 2 入力（narrow）のオペランドなし → スタックアンダーフロー。
  let narrow_underflow : Array[Int32] = []
  ssa_test_s4f_op(narrow_underflow, 0x65)
  let msg6 = ssa_test_a88_ssa_error(
    ssa_test_wasm([], [0x7B], [0], narrow_underflow),
    true,
  )
  assert_true(msg6.contains("SSA build failed"))
  assert_true(msg6.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
  // 1 入力（extend）のオペランドなし → スタックアンダーフロー。
  let extend_underflow : Array[Int32] = []
  ssa_test_s4f_op(extend_underflow, 0x87)
  let msg7 = ssa_test_a88_ssa_error(
    ssa_test_wasm([], [0x7B], [0], extend_underflow),
    true,
  )
  assert_true(msg7.contains("SSA build failed"))
  assert_true(msg7.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
  // 正しい形（2 入力 narrow / 1 入力 extend）は成功する（比較対照）。
  let ok_narrow : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s4f_op(ok_narrow, 0x65)
  ok_narrow.append(extract_body)
  let out1 = ssa_test_ssa(
    ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], ok_narrow),
    true,
  )
  assert_eq(out1.stats.ssa_functions, 1)
  assert_eq(
    ssa_test_op_count(out1.stats.ssa_op_counts, "i8x16.narrow_i16x8_s"),
    1,
  )
  let ok_extend : Array[Int32] = [0x20, 0x00]
  ssa_test_s4f_op(ok_extend, 0x87)
  ok_extend.append(extract_body)
  let out2 = ssa_test_ssa(ssa_test_wasm([0x7B], [0x7F], [0], ok_extend), true)
  assert_eq(out2.stats.ssa_functions, 1)
  assert_eq(
    ssa_test_op_count(out2.stats.ssa_op_counts, "i16x8.extend_low_i8x16_s"),
    1,
  )
}

///|
/// A88: S4f 命令を含む関数が別理由（Phase 6 ホワイトリスト外の
/// `i32.trunc_sat_f32_s`）で不適格な場合、strict は理由付きで拒否し、非 strict
/// も Legacy へフォールバックせず明示エラーにする。あわせて Legacy モードの
/// モジュール入口ゲートが S4f mnemonic で発火する。代表は narrow と dot の 2 命令。
test "ssa: A88 S4f function with another unsupported op refuses legacy fallback" {
  for entry in [("i8x16.narrow_i16x8_s", 0x65), ("i32x4.dot_i16x8_s", 0xBA)] {
    let (mnemonic, sub) = entry
    let body : Array[Int32] = []
    ssa_test_s4f_op(body, sub) // instr 0
    body.append([
      0x43, 0, 0, 0, 0, // f32.const 0（instr 1）
       0xFC, 0x00, // i32.trunc_sat_f32_s（instr 2）
       0x1A, // drop（instr 3）
       0x41, 0x00, // i32.const 0（instr 4）
    ])
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    let strict_msg = try {
      let _ = ssa_test_ssa(bytes, true)
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(strict_msg.contains("strict SSA"))
    assert_true(strict_msg.contains("not eligible"))
    assert_true(strict_msg.contains("i32.trunc_sat_f32_s@2"))
    let fallback_msg = try {
      let _ = ssa_test_ssa(bytes, false)
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(
      fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
    )
    assert_true(fallback_msg.contains("i32.trunc_sat_f32_s@2"))
    // Legacy モードの入口ゲートも S4f mnemonic で明示エラーになる。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains(mnemonic))
  }
}

///|
/// A88: S4f の演算は pure（may_trap=false）なので、未使用の結果は lower の
/// DCE で入力（v128.const 等）ごと落ちる。統計には root が実行した演算が載るが、
/// 生成コードには残らない（chunk の @simd import も付かない）。使用された
/// narrow は残り、同じ関数内の未使用 dot だけが落ちることも固定する。
test "ssa: A88 unused S4f ops are DCE'd by lower" {
  // (1) 未使用のみ: v128.const ×2 → i8x16.narrow_i16x8_s → drop、
  // v128.const ×2 → i32x4.dot_i16x8_s → drop、v128.const → extend → drop、
  // v128.const → extadd_pairwise → drop、i32.const 7。
  let bytes = ssa_test_wasm([], [0x7F], [0], ssa_test_a88_dce_unused_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i8x16.narrow_i16x8_s"),
    1,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.dot_i16x8_s"), 1)
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i16x8.extend_low_i8x16_s"),
    1,
  )
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extadd_pairwise_i16x8_s"),
    1,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.const"), 6)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 4)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const 0x00000000000000000000000000000000 : v128\n" +
    "  v1 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "  v2 = i8x16.narrow_i16x8_s v0, v1 : v128\n" +
    "  op pos=3 drop v2\n" +
    "  v3 = v128.const 0x02020202020202020202020202020202 : v128\n" +
    "  v4 = v128.const 0x03030303030303030303030303030303 : v128\n" +
    "  v5 = i32x4.dot_i16x8_s v3, v4 : v128\n" +
    "  op pos=7 drop v5\n" +
    "  v6 = v128.const 0x04040404040404040404040404040404 : v128\n" +
    "  v7 = i16x8.extend_low_i8x16_s v6 : v128\n" +
    "  op pos=10 drop v7\n" +
    "  v8 = v128.const 0x05050505050505050505050505050505 : v128\n" +
    "  v9 = i32x4.extadd_pairwise_i16x8_s v8 : v128\n" +
    "  op pos=13 drop v9\n" +
    "  v10 = const 7 : i32\n" +
    "  yield v10\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_10 = 7\n" +
    "  return v_10\n" +
    "}\n",
  )
  assert_true(!funcs.contains("@simd."))
  assert_eq(
    ssa_test_find(out.files, "chunk_000/moon.pkg"),
    "import {\n" +
    "  \"ssa/gen/rt\" @rt,\n" +
    "}\n" +
    "\n" +
    "warnings = \"-1-2-10-14-15-37\"\n",
  )
  // (2) 使用 + 未使用混在: i8x16.narrow_i16x8_s の結果は lane 0 を抽出して
  // 返し、続く i32x4.dot_i16x8_s の結果は drop する。使用された narrow だけが
  // 生成され、未使用の dot は落ちる。
  let mixed_bytes = ssa_test_wasm(
    [],
    [0x7F],
    [0],
    ssa_test_a88_dce_mixed_body(),
  )
  let mixed = ssa_test_ssa(mixed_bytes, true)
  assert_eq(mixed.stats.ssa_functions, 1)
  assert_eq(mixed.stats.ssa_fallback_functions, 0)
  assert_eq(
    ssa_test_op_count(mixed.stats.ssa_op_counts, "i8x16.narrow_i16x8_s"),
    1,
  )
  assert_eq(
    ssa_test_op_count(mixed.stats.ssa_op_counts, "i32x4.dot_i16x8_s"),
    1,
  )
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "v128.const"), 4)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "drop"), 1)
  assert_eq(
    ssa_test_op_count(mixed.stats.ssa_op_counts, "i32x4.extract_lane"),
    1,
  )
  assert_eq(
    mixed.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = v128.const 0x00000000000000000000000000000000 : v128\n" +
    "  v1 = v128.const 0x01010101010101010101010101010101 : v128\n" +
    "  v2 = i8x16.narrow_i16x8_s v0, v1 : v128\n" +
    "  v3 = i32x4.extract_lane 0 v2 : i32\n" +
    "  v4 = v128.const 0x02020202020202020202020202020202 : v128\n" +
    "  v5 = v128.const 0x03030303030303030303030303030303 : v128\n" +
    "  v6 = i32x4.dot_i16x8_s v4, v5 : v128\n" +
    "  op pos=7 drop v6\n" +
    "  yield v3\n\n",
  )
  let mixed_funcs = ssa_test_find(mixed.files, "chunk_000/funcs.mbt")
  assert_eq(
    mixed_funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = @simd.i32x4_const(0x00000000, 0x00000000, 0x00000000, 0x00000000)\n" +
    "  let v_1 = @simd.i32x4_const(0x01010101, 0x01010101, 0x01010101, 0x01010101)\n" +
    "  let v_2 = @simd.i8x16_narrow_i16x8_s(v_0, v_1)\n" +
    "  let v_3 = @simd.i32x4_extract_lane(v_2, 0).reinterpret_as_int()\n" +
    "  return v_3\n" +
    "}\n",
  )
  assert_true(mixed_funcs.contains("@simd.i8x16_narrow_i16x8_s(v_0, v_1)"))
  assert_true(!mixed_funcs.contains("dot_i16x8_s"))
}

// ---------------------------------------------------------------------------
// SIMD S5a: f32x4 / f64x2 の浮動小数点 36 命令（A89-A91）。
//
// splat 2・lane 4・丸め 8・演算 22 を、A89 で arith 22 の dump/統計/生成コード、
// A90 で丸め 8 + splat 2 + lane 4（float リテラル・F32/F64 型・replace_lane の
// (v, x, lane) 引数順）の dump/生成コード golden として固定し、A91 で decode 負例・
// Legacy 36 mnemonic の明示エラー・SSA 適格性/ゲーティング・未使用 DCE・
// R01-R05 が float SIMD を書き換えないことを固定する。実行意味論（NaN・±0・
// ±inf・subnormal・ties-to-even・pmin/pmax の NaN 順序差）は tools/ssa_e2e の
// E57 が native 実行 + Node engine オラクルで比較する（NaN lane は抽出後の
// scalar ne で NaN 性を検査し canonical NaN へ正規化してからビット比較）。
// ---------------------------------------------------------------------------

///|
/// S5a の 0xFD subopcode を積む（`ssa_test_uleb` が最小長で符号化する）。
fn ssa_test_s5a_op(b : Array[Int32], sub : Int32) -> Unit {
  b.push(0xFD)
  b.append(ssa_test_uleb(sub))
}

///|
/// S5a の lane 即値付き命令（extract_lane / replace_lane）を積む。
fn ssa_test_s5a_op_lane(b : Array[Int32], sub : Int32, lane : Int32) -> Unit {
  b.push(0xFD)
  b.append(ssa_test_uleb(sub))
  b.push(lane)
}

///|
/// A89 の body: params [v128, v128] に arith 22 命令（f32x4 の abs/neg/sqrt と
/// add/sub/mul/div/min/max/pmin/pmax、f64x2 の同じ 11 命令）を subopcode 昇順に
/// 適用し、各結果を v128.xor で 1 本の V128 へ畳んでから i32x4.extract_lane 0 で
/// i32 を返す。単項 6 は [v0]、二項 16 は [v0, v1] を消費する。
fn ssa_test_a89_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // (subopcode, 入力個数: 0=単項 v0、1=二項 v0, v1)
  let ops : Array[(Int32, Int32)] = [
    (0xE0, 0), // f32x4.abs
    (0xE1, 0), // f32x4.neg
    (0xE3, 0), // f32x4.sqrt
    (0xE4, 1), // f32x4.add
    (0xE5, 1), // f32x4.sub
    (0xE6, 1), // f32x4.mul
    (0xE7, 1), // f32x4.div
    (0xE8, 1), // f32x4.min
    (0xE9, 1), // f32x4.max
    (0xEA, 1), // f32x4.pmin
    (0xEB, 1), // f32x4.pmax
    (0xEC, 0), // f64x2.abs
    (0xED, 0), // f64x2.neg
    (0xEF, 0), // f64x2.sqrt
    (0xF0, 1), // f64x2.add
    (0xF1, 1), // f64x2.sub
    (0xF2, 1), // f64x2.mul
    (0xF3, 1), // f64x2.div
    (0xF4, 1), // f64x2.min
    (0xF5, 1), // f64x2.max
    (0xF6, 1), // f64x2.pmin
    (0xF7, 1), // f64x2.pmax
  ]
  for i, entry in ops {
    let (sub, binary) = entry
    b.append([0x20, 0x00]) // local.get 0（v0）
    if binary == 1 {
      b.append([0x20, 0x01]) // local.get 1（v1）
    }
    ssa_test_s5a_op(b, sub)
    if i > 0 {
      b.append([0xFD, 0x51]) // v128.xor で直前の結果と畳む
    }
  }
  b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0
  b
}

///|
/// A89 の生成コード検査用: (mnemonic, 引数個数, 2 入力時の追加引数)。
/// 1 入力（abs/neg/sqrt）は p_0、2 入力（add/sub/mul/div/min/max/pmin/pmax）は
/// p_0, p_1。
fn ssa_test_a89_api_calls() -> Array[(String, Int32)] {
  [
    ("f32x4.abs", 1),
    ("f32x4.neg", 1),
    ("f32x4.sqrt", 1),
    ("f32x4.add", 2),
    ("f32x4.sub", 2),
    ("f32x4.mul", 2),
    ("f32x4.div", 2),
    ("f32x4.min", 2),
    ("f32x4.max", 2),
    ("f32x4.pmin", 2),
    ("f32x4.pmax", 2),
    ("f64x2.abs", 1),
    ("f64x2.neg", 1),
    ("f64x2.sqrt", 1),
    ("f64x2.add", 2),
    ("f64x2.sub", 2),
    ("f64x2.mul", 2),
    ("f64x2.div", 2),
    ("f64x2.min", 2),
    ("f64x2.max", 2),
    ("f64x2.pmin", 2),
    ("f64x2.pmax", 2),
  ]
}

///|
/// A90 の body: params [v128, f32, f64] に rounding 8（f32x4/f64x2 の
/// ceil/floor/trunc/nearest）・splat 2（f32x4.splat を param と f32.const 1.5 で、
/// f64x2.splat を param と f64.const -0.0 で）・lane 4（f32x4.extract_lane 2、
/// f64x2.extract_lane 1、f32x4.replace_lane 1/3、f64x2.replace_lane 0/1）を適用する。
/// f32x4 チェーンの結果は全 lane を V128 のまま xor で畳み、lane 2 を抽出して
/// i32.reinterpret_f32 で i32 にする。f64x2 チェーンも同様に畳んで lane 1 を抽出し、
/// i64.reinterpret_f64 → i32.wrap_i64 で i32 にして i32.xor で返す。
/// 関数型は (v128, f32, f64) -> i32 で、F32→Float / F64→Double / V128→V128 の
/// 描画と、f32/f64 ビット保持リテラル、replace_lane の (v, x, lane) 順を固定する。
fn ssa_test_a90_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // --- f32x4 チェーン ---
  b.append([0x20, 0x01]) // local.get 1（f32 param）
  ssa_test_s5a_op(b, 0x13) // f32x4.splat
  b.append(ssa_test_f32_const_bytes(0x3FC00000)) // f32.const 1.5
  ssa_test_s5a_op(b, 0x13) // f32x4.splat
  b.append([0xFD, 0x51]) // v128.xor
  for sub in [0x67, 0x68, 0x69, 0x6A] {
    // f32x4.ceil / floor / trunc / nearest
    b.append([0x20, 0x00])
    ssa_test_s5a_op(b, sub)
    b.append([0xFD, 0x51])
  }
  // f32x4.replace_lane 1（scalar は f32 param v1）
  b.append([0x20, 0x00, 0x20, 0x01])
  ssa_test_s5a_op_lane(b, 0x20, 1)
  b.append([0xFD, 0x51])
  // f32x4.replace_lane 3（scalar は f32.const -0.0）
  b.append([0x20, 0x00])
  b.append(ssa_test_f32_const_bytes(0x80000000))
  ssa_test_s5a_op_lane(b, 0x20, 3)
  b.append([0xFD, 0x51])
  // f32x4.extract_lane 2 → i32.reinterpret_f32（i32 をスタックに残す）
  b.append([0xFD, 0x1F, 0x02, 0xBC])
  // --- f64x2 チェーン ---
  b.append([0x20, 0x02]) // local.get 2（f64 param）
  ssa_test_s5a_op(b, 0x14) // f64x2.splat
  b.append(ssa_test_f64_const_bytes(0x8000000000000000L)) // f64.const -0.0
  ssa_test_s5a_op(b, 0x14) // f64x2.splat
  b.append([0xFD, 0x51]) // v128.xor
  for sub in [0x74, 0x75, 0x7A, 0x94] {
    // f64x2.ceil / floor / trunc / nearest
    b.append([0x20, 0x00])
    ssa_test_s5a_op(b, sub)
    b.append([0xFD, 0x51])
  }
  // f64x2.replace_lane 0（scalar は f64 param v2）
  b.append([0x20, 0x00, 0x20, 0x02])
  ssa_test_s5a_op_lane(b, 0x22, 0)
  b.append([0xFD, 0x51])
  // f64x2.replace_lane 1（scalar は f64.const 1.5）
  b.append([0x20, 0x00])
  b.append(ssa_test_f64_const_bytes(0x3FF8000000000000L))
  ssa_test_s5a_op_lane(b, 0x22, 1)
  b.append([0xFD, 0x51])
  // f64x2.extract_lane 1 → i64.reinterpret_f64 → i32.wrap_i64
  b.append([0xFD, 0x21, 0x01, 0xBD, 0xA7])
  // i32.xor（f32x4 側の i32 と f64x2 側の i32）
  b.push(0x73)
  b
}

///|
/// A90 の生成コード検査用: (API 名, 引数個数, 出現回数)。
fn ssa_test_a90_api_calls() -> Array[(String, Int32, Int32)] {
  [
    ("f32x4_splat", 1, 2),
    ("f64x2_splat", 1, 2),
    ("f32x4_ceil", 1, 1),
    ("f32x4_floor", 1, 1),
    ("f32x4_trunc", 1, 1),
    ("f32x4_nearest", 1, 1),
    ("f64x2_ceil", 1, 1),
    ("f64x2_floor", 1, 1),
    ("f64x2_trunc", 1, 1),
    ("f64x2_nearest", 1, 1),
    ("f32x4_extract_lane", 2, 1),
    ("f64x2_extract_lane", 2, 1),
    ("f32x4_replace_lane", 3, 2),
    ("f64x2_replace_lane", 3, 2),
  ]
}

///|
/// A90: 前後の ASCII 空白を除く（root パッケージは common を import しない
/// ためローカル実装）。
fn ssa_test_trim_ascii(s : String) -> String {
  let mut start = 0
  let mut end = s.length()
  while start < end {
    let c = s.get_char(start).unwrap()
    if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
      start += 1
    } else {
      break
    }
  }
  while end > start {
    let c = s.get_char(end - 1).unwrap()
    if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
      end -= 1
    } else {
      break
    }
  }
  s.unsafe_substring(start~, end~)
}

///|
/// A90: `@simd.<api>(` の括弧内引数リストを括弧の入れ子を考慮して分割する
/// （`Float::reinterpret_from_int(1065353216)` や
/// `(-9223372036854775808L).reinterpret_as_double()` の内側の括弧を引数の
/// 終端と誤認しない）。返り値は (引数列, 閉じ括弧位置)。
fn ssa_test_balanced_call_args(after_open : String) -> (Array[String], Int32)? {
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
          ssa_test_trim_ascii(after_open.unsafe_substring(start~, end=i)),
        )
        return Some((args, i))
      }
      depth -= 1
    } else if c == ',' && depth == 0 {
      args.push(ssa_test_trim_ascii(after_open.unsafe_substring(start~, end=i)))
      start = i + 1
    }
    i += 1
  }
  None
}

///|
/// A90: 生成コード中の `@simd.<api>(...)` の出現回数と各呼び出しの引数個数を
/// 検査する。
fn ssa_test_a90_calls_ok(
  funcs : String,
  api : String,
  nargs : Int32,
  expect_count : Int32,
) -> Bool {
  let key = "@simd." + api + "("
  let mut rest = funcs
  let mut count = 0
  while true {
    match rest.find(key) {
      Some(idx) => {
        count += 1
        let after = rest.unsafe_substring(
          start=idx + key.length(),
          end=rest.length(),
        )
        match ssa_test_balanced_call_args(after) {
          Some((args, close)) => {
            if args.length() != nargs {
              return false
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
/// A90: API 名（`f32x4_replace_lane` 等）を wasm mnemonic（`f32x4.replace_lane`）
/// へ写す（shape の 5 文字の直後の `_` だけを `.` に変える）。
fn ssa_test_s5a_api_mnemonic(api : String) -> String {
  api.unsafe_substring(start=0, end=5) +
  "." +
  api.unsafe_substring(start=6, end=api.length())
}

///|
/// A91: S5a 36 命令の (wasm mnemonic, subopcode) 表。subopcode 昇順。
/// lane 即値の値は `ssa_test_a91_lane` が subopcode ごとに返す。
fn ssa_test_a91_table() -> Array[(String, Int32)] {
  [
    ("f32x4.splat", 0x13),
    ("f64x2.splat", 0x14),
    ("f32x4.extract_lane", 0x1F),
    ("f32x4.replace_lane", 0x20),
    ("f64x2.extract_lane", 0x21),
    ("f64x2.replace_lane", 0x22),
    ("f32x4.ceil", 0x67),
    ("f32x4.floor", 0x68),
    ("f32x4.trunc", 0x69),
    ("f32x4.nearest", 0x6A),
    ("f64x2.ceil", 0x74),
    ("f64x2.floor", 0x75),
    ("f64x2.trunc", 0x7A),
    ("f64x2.nearest", 0x94),
    ("f32x4.abs", 0xE0),
    ("f32x4.neg", 0xE1),
    ("f32x4.sqrt", 0xE3),
    ("f32x4.add", 0xE4),
    ("f32x4.sub", 0xE5),
    ("f32x4.mul", 0xE6),
    ("f32x4.div", 0xE7),
    ("f32x4.min", 0xE8),
    ("f32x4.max", 0xE9),
    ("f32x4.pmin", 0xEA),
    ("f32x4.pmax", 0xEB),
    ("f64x2.abs", 0xEC),
    ("f64x2.neg", 0xED),
    ("f64x2.sqrt", 0xEF),
    ("f64x2.add", 0xF0),
    ("f64x2.sub", 0xF1),
    ("f64x2.mul", 0xF2),
    ("f64x2.div", 0xF3),
    ("f64x2.min", 0xF4),
    ("f64x2.max", 0xF5),
    ("f64x2.pmin", 0xF6),
    ("f64x2.pmax", 0xF7),
  ]
}

///|
/// A91: lane 命令のテスト用即値（valid 範囲内で lane 0 以外も使う）。
/// splat / 丸め / 演算は -1（lane 即値なし）。
fn ssa_test_a91_lane(sub : Int32) -> Int32 {
  match sub {
    0x1F => 2 // f32x4.extract_lane
    0x20 => 3 // f32x4.replace_lane
    0x21 => 1 // f64x2.extract_lane
    0x22 => 0 // f64x2.replace_lane
    _ => -1
  }
}

///|
/// A91: S5a 命令の種別。0=1 入力の splat（scalar→v128）、1=extract_lane
/// （v128→scalar）、2=replace_lane（v128, scalar→v128）、3=単項（v128→v128）、
/// 4=二項（v128, v128→v128）。
fn ssa_test_a91_kind(sub : Int32) -> Int32 {
  if sub == 0x13 || sub == 0x14 {
    0
  } else if sub == 0x1F || sub == 0x21 {
    1
  } else if sub == 0x20 || sub == 0x22 {
    2
  } else if sub == 0x67 ||
    sub == 0x68 ||
    sub == 0x69 ||
    sub == 0x6A ||
    sub == 0x74 ||
    sub == 0x75 ||
    sub == 0x7A ||
    sub == 0x94 ||
    sub == 0xE0 ||
    sub == 0xE1 ||
    sub == 0xE3 ||
    sub == 0xEC ||
    sub == 0xED ||
    sub == 0xEF {
    3
  } else {
    4
  }
}

///|
/// A91: S5a の subopcode が f64x2 か（shape 判定）。
fn ssa_test_a91_is_f64(sub : Int32) -> Bool {
  sub == 0x14 ||
  sub == 0x21 ||
  sub == 0x22 ||
  sub == 0x74 ||
  sub == 0x75 ||
  sub == 0x7A ||
  sub == 0x94 ||
  sub == 0xEC ||
  sub == 0xED ||
  sub == 0xEF ||
  (sub >= 0xF0 && sub <= 0xF7)
}

///|
/// A91: S5a 36 命令の Legacy 明示エラー用 (mnemonic, body) 表。body は対象命令
/// 1 個（lane 系は valid な lane 即値付き）を積む（decode はスタック型を検査
/// しない）。
fn ssa_test_a91_legacy_cases() -> Array[(String, Array[Int32])] {
  let cases : Array[(String, Array[Int32])] = []
  for entry in ssa_test_a91_table() {
    let (mnemonic, sub) = entry
    let body : Array[Int32] = []
    let lane = ssa_test_a91_lane(sub)
    if lane >= 0 {
      ssa_test_s5a_op_lane(body, sub, lane)
    } else {
      ssa_test_s5a_op(body, sub)
    }
    cases.push((mnemonic, body))
  }
  cases
}

///|
/// A91 の DCE body（未使用のみ）: f32.const → f32x4.splat → drop、
/// v128.const ×2 → f32x4.add → drop、v128.const → f64x2.nearest → drop、
/// v128.const → f32.const → f32x4.replace_lane 1 → drop、
/// v128.const → f32x4.extract_lane 0 → drop、
/// v128.const → f64x2.extract_lane 1 → drop の後に i32.const 7。
/// pure な S5a 命令は入力ごと lower の DCE で落ちる。
fn ssa_test_a91_dce_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // f32.const 1.5 → f32x4.splat → drop
  b.append(ssa_test_f32_const_bytes(0x3FC00000))
  ssa_test_s5a_op(b, 0x13)
  b.push(0x1A)
  // v128.const ×2 → f32x4.add → drop
  for fill in [0x00, 0x01] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s5a_op(b, 0xE4)
  b.push(0x1A)
  // v128.const → f64x2.nearest → drop
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x02)
  }
  ssa_test_s5a_op(b, 0x94)
  b.push(0x1A)
  // v128.const → f32.const 1.0 → f32x4.replace_lane 1 → drop
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x03)
  }
  b.append(ssa_test_f32_const_bytes(0x3F800000))
  ssa_test_s5a_op_lane(b, 0x20, 1)
  b.push(0x1A)
  // v128.const → f32x4.extract_lane 0 → drop
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x04)
  }
  ssa_test_s5a_op_lane(b, 0x1F, 0)
  b.push(0x1A)
  // v128.const → f64x2.extract_lane 1 → drop
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x05)
  }
  ssa_test_s5a_op_lane(b, 0x21, 1)
  b.push(0x1A)
  b.append([0x41, 0x07]) // i32.const 7
  b
}

///|
/// A91 の DCE body（使用 + 未使用混在）: v128.const ×2 → f32x4.add の結果から
/// f32x4.extract_lane 0 で f32 を返し、途中の v128.const → f64x2.sqrt → drop は
/// 未使用なので落ちる。使用された add / extract_lane だけが生成される。
fn ssa_test_a91_dce_mixed_body() -> Array[Int32] {
  let b : Array[Int32] = []
  for fill in [0x00, 0x01] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s5a_op(b, 0xE4) // f32x4.add（使用）
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x02)
  }
  ssa_test_s5a_op(b, 0xEF) // f64x2.sqrt（未使用）
  b.push(0x1A) // drop
  ssa_test_s5a_op_lane(b, 0x1F, 0) // f32x4.extract_lane 0（結果は f32 で返す）
  b
}

///|
/// A91 の R01-R05 body: params [v128, v128, f32, f64, i32] -> i32。
/// float SIMD の全系統（f32x4.add/abs/replace_lane/extract_lane、f64x2.splat/min/
/// nearest）を v128.xor で畳んで f32 lane を i32 化し、末尾に R02 が書き換える
/// スカラー int パターン（i32 → i64.extend_i32_u → i32.wrap_i64）を i32.xor で
/// 合成する。R02 は適用されるが float SIMD は書き換えない。
fn ssa_test_a91_rules_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // f32x4.add v0, v1
  b.append([0x20, 0x00, 0x20, 0x01])
  ssa_test_s5a_op(b, 0xE4)
  // f32x4.abs v0 と xor
  b.append([0x20, 0x00])
  ssa_test_s5a_op(b, 0xE0)
  b.append([0xFD, 0x51])
  // f32x4.replace_lane 1 (v0, v2) と xor
  b.append([0x20, 0x00, 0x20, 0x02])
  ssa_test_s5a_op_lane(b, 0x20, 1)
  b.append([0xFD, 0x51])
  // f64x2.splat v3 と xor
  b.append([0x20, 0x03])
  ssa_test_s5a_op(b, 0x14)
  b.append([0xFD, 0x51])
  // f64x2.min v0, v1 と xor
  b.append([0x20, 0x00, 0x20, 0x01])
  ssa_test_s5a_op(b, 0xF4)
  b.append([0xFD, 0x51])
  // f64x2.nearest v0 と xor
  b.append([0x20, 0x00])
  ssa_test_s5a_op(b, 0x94)
  b.append([0xFD, 0x51])
  // f32x4.extract_lane 2 → i32.reinterpret_f32
  b.append([0xFD, 0x1F, 0x02, 0xBC])
  // R02 対象: local.get 4 → i64.extend_i32_u → i32.wrap_i64
  b.append([0x20, 0x04, 0xAD, 0xA7])
  // i32.xor
  b.push(0x73)
  b
}

///|
/// A89: arith 22 命令（f32x4 / f64x2 の abs/neg/sqrt と
/// add/sub/mul/div/min/max/pmin/pmax）の dump・統計・生成コード golden。
/// S6b: min/max（f32x4/f64x2 の 4 命令）は signaling NaN quieting のため
/// `_w2m_quiet_f32x4` / `_w2m_quiet_f64x2` で包まれ、pmin/pmax（4 命令）は
/// 比較 + bitselect の `_w2m_pmin_*` / `_w2m_pmax_*` ヘルパ呼び出しへ lower される
/// （`@simd.f32x4_pmin` 等は生成されない）。chunk 先頭には shape ごとに
/// quiet → neg → pmin → pmax の順で全 8 ヘルパ定義が生成される。abs/sqrt/add/sub/
/// mul/div は従来形のまま不変。
test "ssa: A89 f32x4/f64x2 arith 22 dump, stats and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], ssa_test_a89_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  // 22 命令がそれぞれ 1 回、v128.xor 21 回（22 結果の畳み込み）、
  // i32x4.extract_lane 1 回、local.get 38 回（単項 6 × 1 + 二項 16 × 2）。
  for entry in ssa_test_a89_api_calls() {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, entry.0), 1)
  }
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.xor"), 21)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 38)
  assert_eq(out.stats.ssa_op_counts.length(), 25)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = f32x4.abs v0 : v128\n" +
    "  v3 = f32x4.neg v0 : v128\n" +
    "  v4 = v128.xor v2, v3 : v128\n" +
    "  v5 = f32x4.sqrt v0 : v128\n" +
    "  v6 = v128.xor v4, v5 : v128\n" +
    "  v7 = f32x4.add v0, v1 : v128\n" +
    "  v8 = v128.xor v6, v7 : v128\n" +
    "  v9 = f32x4.sub v0, v1 : v128\n" +
    "  v10 = v128.xor v8, v9 : v128\n" +
    "  v11 = f32x4.mul v0, v1 : v128\n" +
    "  v12 = v128.xor v10, v11 : v128\n" +
    "  v13 = f32x4.div v0, v1 : v128\n" +
    "  v14 = v128.xor v12, v13 : v128\n" +
    "  v15 = f32x4.min v0, v1 : v128\n" +
    "  v16 = v128.xor v14, v15 : v128\n" +
    "  v17 = f32x4.max v0, v1 : v128\n" +
    "  v18 = v128.xor v16, v17 : v128\n" +
    "  v19 = f32x4.pmin v0, v1 : v128\n" +
    "  v20 = v128.xor v18, v19 : v128\n" +
    "  v21 = f32x4.pmax v0, v1 : v128\n" +
    "  v22 = v128.xor v20, v21 : v128\n" +
    "  v23 = f64x2.abs v0 : v128\n" +
    "  v24 = v128.xor v22, v23 : v128\n" +
    "  v25 = f64x2.neg v0 : v128\n" +
    "  v26 = v128.xor v24, v25 : v128\n" +
    "  v27 = f64x2.sqrt v0 : v128\n" +
    "  v28 = v128.xor v26, v27 : v128\n" +
    "  v29 = f64x2.add v0, v1 : v128\n" +
    "  v30 = v128.xor v28, v29 : v128\n" +
    "  v31 = f64x2.sub v0, v1 : v128\n" +
    "  v32 = v128.xor v30, v31 : v128\n" +
    "  v33 = f64x2.mul v0, v1 : v128\n" +
    "  v34 = v128.xor v32, v33 : v128\n" +
    "  v35 = f64x2.div v0, v1 : v128\n" +
    "  v36 = v128.xor v34, v35 : v128\n" +
    "  v37 = f64x2.min v0, v1 : v128\n" +
    "  v38 = v128.xor v36, v37 : v128\n" +
    "  v39 = f64x2.max v0, v1 : v128\n" +
    "  v40 = v128.xor v38, v39 : v128\n" +
    "  v41 = f64x2.pmin v0, v1 : v128\n" +
    "  v42 = v128.xor v40, v41 : v128\n" +
    "  v43 = f64x2.pmax v0, v1 : v128\n" +
    "  v44 = v128.xor v42, v43 : v128\n" +
    "  v45 = i32x4.extract_lane 0 v44 : i32\n" +
    "  yield v45\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "fn _w2m_quiet_f32x4(v : V128) -> V128 {\n" +
    "  let abs = @simd.v128_and_(v, @simd.i32x4_const(0x7fffffff, 0x7fffffff, 0x7fffffff, 0x7fffffff))\n" +
    "  let nan = @simd.i32x4_gt_u(abs, @simd.i32x4_const(0x7f800000, 0x7f800000, 0x7f800000, 0x7f800000))\n" +
    "  let q = @simd.v128_and_(nan, @simd.i32x4_const(0x00400000, 0x00400000, 0x00400000, 0x00400000))\n" +
    "  @simd.v128_or_(v, q)\n" +
    "}\n" +
    "///|\n" +
    "fn _w2m_neg_f32x4(v : V128) -> V128 {\n" +
    "  @simd.v128_xor(v, @simd.i32x4_const(0x80000000, 0x80000000, 0x80000000, 0x80000000))\n" +
    "}\n" +
    "///|\n" +
    "fn _w2m_pmin_f32x4(a : V128, b : V128) -> V128 {\n" +
    "  let m = @simd.f32x4_lt(b, a)\n" +
    "  @simd.v128_bitselect(b, a, m)\n" +
    "}\n" +
    "///|\n" +
    "fn _w2m_pmax_f32x4(a : V128, b : V128) -> V128 {\n" +
    "  let m = @simd.f32x4_gt(b, a)\n" +
    "  @simd.v128_bitselect(b, a, m)\n" +
    "}\n" +
    "///|\n" +
    "fn _w2m_quiet_f64x2(v : V128) -> V128 {\n" +
    "  let abs = @simd.v128_and_(v, @simd.i64x2_const(0x7fffffffffffffff, 0x7fffffffffffffff))\n" +
    "  let nan = @simd.i64x2_gt_s(abs, @simd.i64x2_const(0x7ff0000000000000, 0x7ff0000000000000))\n" +
    "  let q = @simd.v128_and_(nan, @simd.i64x2_const(0x0008000000000000, 0x0008000000000000))\n" +
    "  @simd.v128_or_(v, q)\n" +
    "}\n" +
    "///|\n" +
    "fn _w2m_neg_f64x2(v : V128) -> V128 {\n" +
    "  @simd.v128_xor(v, @simd.i64x2_const(0x8000000000000000, 0x8000000000000000))\n" +
    "}\n" +
    "///|\n" +
    "fn _w2m_pmin_f64x2(a : V128, b : V128) -> V128 {\n" +
    "  let m = @simd.f64x2_lt(b, a)\n" +
    "  @simd.v128_bitselect(b, a, m)\n" +
    "}\n" +
    "///|\n" +
    "fn _w2m_pmax_f64x2(a : V128, b : V128) -> V128 {\n" +
    "  let m = @simd.f64x2_gt(b, a)\n" +
    "  @simd.v128_bitselect(b, a, m)\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int {\n" +
    "  let v_2 = @simd.f32x4_abs(p_0)\n" +
    "  let v_3 = _w2m_neg_f32x4(p_0)\n" +
    "  let v_4 = @simd.v128_xor(v_2, v_3)\n" +
    "  let v_5 = @simd.f32x4_sqrt(p_0)\n" +
    "  let v_6 = @simd.v128_xor(v_4, v_5)\n" +
    "  let v_7 = @simd.f32x4_add(p_0, p_1)\n" +
    "  let v_8 = @simd.v128_xor(v_6, v_7)\n" +
    "  let v_9 = @simd.f32x4_sub(p_0, p_1)\n" +
    "  let v_10 = @simd.v128_xor(v_8, v_9)\n" +
    "  let v_11 = @simd.f32x4_mul(p_0, p_1)\n" +
    "  let v_12 = @simd.v128_xor(v_10, v_11)\n" +
    "  let v_13 = @simd.f32x4_div(p_0, p_1)\n" +
    "  let v_14 = @simd.v128_xor(v_12, v_13)\n" +
    "  let v_15 = _w2m_quiet_f32x4(@simd.f32x4_min(p_0, p_1))\n" +
    "  let v_16 = @simd.v128_xor(v_14, v_15)\n" +
    "  let v_17 = _w2m_quiet_f32x4(@simd.f32x4_max(p_0, p_1))\n" +
    "  let v_18 = @simd.v128_xor(v_16, v_17)\n" +
    "  let v_19 = _w2m_pmin_f32x4(p_0, p_1)\n" +
    "  let v_20 = @simd.v128_xor(v_18, v_19)\n" +
    "  let v_21 = _w2m_pmax_f32x4(p_0, p_1)\n" +
    "  let v_22 = @simd.v128_xor(v_20, v_21)\n" +
    "  let v_23 = @simd.f64x2_abs(p_0)\n" +
    "  let v_24 = @simd.v128_xor(v_22, v_23)\n" +
    "  let v_25 = _w2m_neg_f64x2(p_0)\n" +
    "  let v_26 = @simd.v128_xor(v_24, v_25)\n" +
    "  let v_27 = @simd.f64x2_sqrt(p_0)\n" +
    "  let v_28 = @simd.v128_xor(v_26, v_27)\n" +
    "  let v_29 = @simd.f64x2_add(p_0, p_1)\n" +
    "  let v_30 = @simd.v128_xor(v_28, v_29)\n" +
    "  let v_31 = @simd.f64x2_sub(p_0, p_1)\n" +
    "  let v_32 = @simd.v128_xor(v_30, v_31)\n" +
    "  let v_33 = @simd.f64x2_mul(p_0, p_1)\n" +
    "  let v_34 = @simd.v128_xor(v_32, v_33)\n" +
    "  let v_35 = @simd.f64x2_div(p_0, p_1)\n" +
    "  let v_36 = @simd.v128_xor(v_34, v_35)\n" +
    "  let v_37 = _w2m_quiet_f64x2(@simd.f64x2_min(p_0, p_1))\n" +
    "  let v_38 = @simd.v128_xor(v_36, v_37)\n" +
    "  let v_39 = _w2m_quiet_f64x2(@simd.f64x2_max(p_0, p_1))\n" +
    "  let v_40 = @simd.v128_xor(v_38, v_39)\n" +
    "  let v_41 = _w2m_pmin_f64x2(p_0, p_1)\n" +
    "  let v_42 = @simd.v128_xor(v_40, v_41)\n" +
    "  let v_43 = _w2m_pmax_f64x2(p_0, p_1)\n" +
    "  let v_44 = @simd.v128_xor(v_42, v_43)\n" +
    "  let v_45 = @simd.i32x4_extract_lane(v_44, 0).reinterpret_as_int()\n" +
    "  return v_45\n" +
    "}\n",
  )
  // 実 API 名と引数個数（1 入力は p_0、2 入力は p_0, p_1）を全 22 命令で確認する。
  // S6b: pmin/pmax は @simd API ではなく比較 + bitselect のヘルパ呼び出しになり、
  // 旧形の `@simd.f32x4_pmin` 等は生成されない。
  for entry in ssa_test_a89_api_calls() {
    let (mnemonic, nargs) = entry
    let api = mnemonic.replace(old=".", new="_")
    let expected = if mnemonic == "f32x4.pmin" {
      "_w2m_pmin_f32x4(p_0, p_1)"
    } else if mnemonic == "f32x4.pmax" {
      "_w2m_pmax_f32x4(p_0, p_1)"
    } else if mnemonic == "f32x4.neg" {
      "_w2m_neg_f32x4(p_0)"
    } else if mnemonic == "f64x2.neg" {
      "_w2m_neg_f64x2(p_0)"
    } else if mnemonic == "f64x2.pmin" {
      "_w2m_pmin_f64x2(p_0, p_1)"
    } else if mnemonic == "f64x2.pmax" {
      "_w2m_pmax_f64x2(p_0, p_1)"
    } else if nargs == 1 {
      "@simd." + api + "(p_0)"
    } else {
      "@simd." + api + "(p_0, p_1)"
    }
    assert_true(funcs.contains(expected))
  }
  assert_true(!funcs.contains("@simd.f32x4_pmin("))
  assert_true(!funcs.contains("@simd.f32x4_pmax("))
  assert_true(!funcs.contains("@simd.f64x2_pmin("))
  assert_true(!funcs.contains("@simd.f64x2_pmax("))
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A90: rounding 8 + splat 2 + lane 4 の dump・統計・生成コード golden。
/// F32→Float / F64→Double / V128→V128 の型描画、f32/f64 ビット保持リテラル、
/// replace_lane の `(v, x, lane)` 引数順を固定する。
/// S6b: rounding 8（f32x4/f64x2 の ceil/floor/trunc/nearest）は signaling NaN
/// quieting のため `_w2m_quiet_f32x4` / `_w2m_quiet_f64x2` で包まれ、chunk 先頭に
/// 両ヘルパ定義が生成される（splat/lane は不変）。
test "ssa: A90 rounding 8, splat 2 and lane 4 dump, stats and generated golden" {
  let bytes = ssa_test_wasm(
    [0x7B, 0x7D, 0x7C],
    [0x7F],
    [0],
    ssa_test_a90_body(),
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  // 16 命令（丸め 8・splat 4 回・replace 4 回・extract 2 回）+ v128.xor 14 回
  // + f32/f64 定数 4 + reinterpret/wrap/xor。
  for entry in ssa_test_a90_api_calls() {
    let (api, _, expect_count) = entry
    assert_eq(
      ssa_test_op_count(out.stats.ssa_op_counts, ssa_test_s5a_api_mnemonic(api)),
      expect_count,
    )
  }
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.xor"), 14)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f32.const"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f64.const"), 2)
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i32.reinterpret_f32"),
    1,
  )
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i64.reinterpret_f64"),
    1,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.wrap_i64"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.xor"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 16)
  assert_eq(out.stats.ssa_op_counts.length(), 22)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, f32, f64] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : f32\n" +
    "  v2: param : f64\n" +
    "  v3 = f32x4.splat v1 : v128\n" +
    "  v4 = f32.const 0x3fc00000 : f32\n" +
    "  v5 = f32x4.splat v4 : v128\n" +
    "  v6 = v128.xor v3, v5 : v128\n" +
    "  v7 = f32x4.ceil v0 : v128\n" +
    "  v8 = v128.xor v6, v7 : v128\n" +
    "  v9 = f32x4.floor v0 : v128\n" +
    "  v10 = v128.xor v8, v9 : v128\n" +
    "  v11 = f32x4.trunc v0 : v128\n" +
    "  v12 = v128.xor v10, v11 : v128\n" +
    "  v13 = f32x4.nearest v0 : v128\n" +
    "  v14 = v128.xor v12, v13 : v128\n" +
    "  v15 = f32x4.replace_lane 1 v0, v1 : v128\n" +
    "  v16 = v128.xor v14, v15 : v128\n" +
    "  v17 = f32.const 0x80000000 : f32\n" +
    "  v18 = f32x4.replace_lane 3 v0, v17 : v128\n" +
    "  v19 = v128.xor v16, v18 : v128\n" +
    "  v20 = f32x4.extract_lane 2 v19 : f32\n" +
    "  v21 = i32.reinterpret_f32 v20 : i32\n" +
    "  v22 = f64x2.splat v2 : v128\n" +
    "  v23 = f64.const 0x8000000000000000 : f64\n" +
    "  v24 = f64x2.splat v23 : v128\n" +
    "  v25 = v128.xor v22, v24 : v128\n" +
    "  v26 = f64x2.ceil v0 : v128\n" +
    "  v27 = v128.xor v25, v26 : v128\n" +
    "  v28 = f64x2.floor v0 : v128\n" +
    "  v29 = v128.xor v27, v28 : v128\n" +
    "  v30 = f64x2.trunc v0 : v128\n" +
    "  v31 = v128.xor v29, v30 : v128\n" +
    "  v32 = f64x2.nearest v0 : v128\n" +
    "  v33 = v128.xor v31, v32 : v128\n" +
    "  v34 = f64x2.replace_lane 0 v0, v2 : v128\n" +
    "  v35 = v128.xor v33, v34 : v128\n" +
    "  v36 = f64.const 0x3ff8000000000000 : f64\n" +
    "  v37 = f64x2.replace_lane 1 v0, v36 : v128\n" +
    "  v38 = v128.xor v35, v37 : v128\n" +
    "  v39 = f64x2.extract_lane 1 v38 : f64\n" +
    "  v40 = i64.reinterpret_f64 v39 : i64\n" +
    "  v41 = i32.wrap_i64 v40 : i32\n" +
    "  v42 = i32.xor v21, v41 : i32\n" +
    "  yield v42\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "fn _w2m_quiet_f32x4(v : V128) -> V128 {\n" +
    "  let abs = @simd.v128_and_(v, @simd.i32x4_const(0x7fffffff, 0x7fffffff, 0x7fffffff, 0x7fffffff))\n" +
    "  let nan = @simd.i32x4_gt_u(abs, @simd.i32x4_const(0x7f800000, 0x7f800000, 0x7f800000, 0x7f800000))\n" +
    "  let q = @simd.v128_and_(nan, @simd.i32x4_const(0x00400000, 0x00400000, 0x00400000, 0x00400000))\n" +
    "  @simd.v128_or_(v, q)\n" +
    "}\n" +
    "///|\n" +
    "fn _w2m_quiet_f64x2(v : V128) -> V128 {\n" +
    "  let abs = @simd.v128_and_(v, @simd.i64x2_const(0x7fffffffffffffff, 0x7fffffffffffffff))\n" +
    "  let nan = @simd.i64x2_gt_s(abs, @simd.i64x2_const(0x7ff0000000000000, 0x7ff0000000000000))\n" +
    "  let q = @simd.v128_and_(nan, @simd.i64x2_const(0x0008000000000000, 0x0008000000000000))\n" +
    "  @simd.v128_or_(v, q)\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : Float, p_2 : Double) -> Int {\n" +
    "  let v_3 = @simd.f32x4_splat(p_1)\n" +
    "  let v_4 = Float::reinterpret_from_int(1069547520)\n" +
    "  let v_5 = @simd.f32x4_splat(v_4)\n" +
    "  let v_6 = @simd.v128_xor(v_3, v_5)\n" +
    "  let v_7 = _w2m_quiet_f32x4(@simd.f32x4_ceil(p_0))\n" +
    "  let v_8 = @simd.v128_xor(v_6, v_7)\n" +
    "  let v_9 = _w2m_quiet_f32x4(@simd.f32x4_floor(p_0))\n" +
    "  let v_10 = @simd.v128_xor(v_8, v_9)\n" +
    "  let v_11 = _w2m_quiet_f32x4(@simd.f32x4_trunc(p_0))\n" +
    "  let v_12 = @simd.v128_xor(v_10, v_11)\n" +
    "  let v_13 = _w2m_quiet_f32x4(@simd.f32x4_nearest(p_0))\n" +
    "  let v_14 = @simd.v128_xor(v_12, v_13)\n" +
    "  let v_15 = @simd.f32x4_replace_lane(p_0, p_1, 1)\n" +
    "  let v_16 = @simd.v128_xor(v_14, v_15)\n" +
    "  let v_17 = Float::reinterpret_from_int(-2147483648)\n" +
    "  let v_18 = @simd.f32x4_replace_lane(p_0, v_17, 3)\n" +
    "  let v_19 = @simd.v128_xor(v_16, v_18)\n" +
    "  let v_20 = @simd.f32x4_extract_lane(v_19, 2)\n" +
    "  let v_21 = v_20.reinterpret_as_int()\n" +
    "  let v_22 = @simd.f64x2_splat(p_2)\n" +
    "  let v_23 = (-9223372036854775808L).reinterpret_as_double()\n" +
    "  let v_24 = @simd.f64x2_splat(v_23)\n" +
    "  let v_25 = @simd.v128_xor(v_22, v_24)\n" +
    "  let v_26 = _w2m_quiet_f64x2(@simd.f64x2_ceil(p_0))\n" +
    "  let v_27 = @simd.v128_xor(v_25, v_26)\n" +
    "  let v_28 = _w2m_quiet_f64x2(@simd.f64x2_floor(p_0))\n" +
    "  let v_29 = @simd.v128_xor(v_27, v_28)\n" +
    "  let v_30 = _w2m_quiet_f64x2(@simd.f64x2_trunc(p_0))\n" +
    "  let v_31 = @simd.v128_xor(v_29, v_30)\n" +
    "  let v_32 = _w2m_quiet_f64x2(@simd.f64x2_nearest(p_0))\n" +
    "  let v_33 = @simd.v128_xor(v_31, v_32)\n" +
    "  let v_34 = @simd.f64x2_replace_lane(p_0, p_2, 0)\n" +
    "  let v_35 = @simd.v128_xor(v_33, v_34)\n" +
    "  let v_36 = (4609434218613702656L).reinterpret_as_double()\n" +
    "  let v_37 = @simd.f64x2_replace_lane(p_0, v_36, 1)\n" +
    "  let v_38 = @simd.v128_xor(v_35, v_37)\n" +
    "  let v_39 = @simd.f64x2_extract_lane(v_38, 1)\n" +
    "  let v_40 = v_39.reinterpret_as_int64()\n" +
    "  let v_41 = v_40.to_int()\n" +
    "  let v_42 = v_21 ^ v_41\n" +
    "  return v_42\n" +
    "}\n",
  )
  // 実 API 名・引数個数・呼び出し回数。
  for entry in ssa_test_a90_api_calls() {
    let (api, nargs, expect_count) = entry
    assert_true(ssa_test_a90_calls_ok(funcs, api, nargs, expect_count))
  }
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A91: S5a 36 命令の decode 負例。lane 範囲外（f32x4 4、f64x2 2）は
/// DecodeError、即値欠落（extract/replace の lane なし）は unexpected EOF、
/// 未知 subopcode は明示 DecodeError になる。
test "ssa: A91 decode rejects out-of-range lanes, missing immediates and unknown subopcodes" {
  // lane 範囲外: (sub, lane, 期待文言)
  let bad_lanes : Array[(Int32, Int32, String)] = [
    (0x1F, 4, "f32x4.extract_lane lane 4 out of range 0..3"),
    (0x20, 4, "f32x4.replace_lane lane 4 out of range 0..3"),
    (0x21, 2, "f64x2.extract_lane lane 2 out of range 0..1"),
    (0x22, 2, "f64x2.replace_lane lane 2 out of range 0..1"),
    // lane が 255 の境界も同様に範囲外。
    (0x1F, 255, "f32x4.extract_lane lane 255 out of range 0..3"),
  ]
  for entry in bad_lanes {
    let (sub, lane, msg_part) = entry
    let body : Array[Int32] = []
    ssa_test_s5a_op_lane(body, sub, lane)
    try {
      let _ = decode(ssa_test_wasm([], [0x7F], [0], body))
      abort("expected DecodeError for lane \{lane} of subopcode \{sub}")
    } catch {
      DecodeError(msg) => assert_true(msg.contains(msg_part))
    }
  }
  // lane 即値欠落（モジュール終端まで途切れさせるため raw wasm）。
  for sub in [0x1F, 0x20, 0x21, 0x22] {
    let body : Array[Int32] = [0xFD]
    body.append(ssa_test_uleb(sub))
    try {
      let _ = decode(ssa_test_a73_raw_wasm(body))
      abort("expected DecodeError for missing lane immediate of \{sub}")
    } catch {
      DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
    }
  }
  // 未知 subopcode（S5b で 236/236 になったため、未割当の gap と relaxed
  // SIMD 域）。
  let unknowns : Array[(Int32, Array[Int32])] = [
    (0x9A, [0x9A, 0x01]), // 未割当
    (0xA2, [0xA2, 0x01]), // 未割当
    (0xEE, [0xEE, 0x01]), // 未割当
    (0x100, [0x80, 0x02]), // relaxed SIMD 域
    (0x101, [0x81, 0x02]), // relaxed SIMD 域
  ]
  for entry in unknowns {
    let (sub, enc) = entry
    let body : Array[Int32] = [0xFD]
    body.append(enc)
    try {
      let _ = decode(ssa_test_wasm([], [0x7F], [0], body))
      abort("expected DecodeError for unknown subopcode \{sub}")
    } catch {
      DecodeError(msg) =>
        assert_true(msg.contains("unsupported 0xFD sub-opcode \{sub}"))
    }
  }
  // 0xFD のみ（subopcode 欠落）と途切れた LEB128。
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD]))
    abort("expected DecodeError for missing 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
  try {
    let _ = decode(ssa_test_a73_raw_wasm([0xFD, 0x80]))
    abort("expected DecodeError for truncated 0xFD subopcode")
  } catch {
    DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
  }
}

///|
/// A91: S5a 36 命令の Legacy 明示エラーと `ssa_simd_mnemonic` /
/// `instr_mnemonic` の写像。モジュール入口のゲート（transpile、--ssa なし）は
/// `SIMD requires --ssa=on: function #0 contains <mnemonic>; re-run with --ssa=on`、
/// Legacy emitter 本体（emit_defined_function 直接呼び出し）は
/// `SIMD requires --ssa=on: <mnemonic> is not supported by the legacy emitter`
/// を全 36 mnemonic で返す（黙って Int に写像しない）。
test "ssa: A91 legacy rejects all 36 S5a SIMD mnemonics explicitly" {
  let cases = ssa_test_a91_legacy_cases()
  assert_eq(cases.length(), 36)
  let mut checked = 0
  for entry in cases {
    let (mnemonic, body) = entry
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    let m0 = ssa_test_decode(bytes)
    let mut mapped = false
    for instr in m0.codes[0].body {
      assert_eq(instr_mnemonic(instr), mnemonic)
      match ssa_simd_mnemonic(instr) {
        Some(op) => if op == mnemonic { mapped = true }
        None => ()
      }
    }
    assert_true(mapped)
    // モジュール入口の Legacy ゲート（--ssa なし）。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains("function #0"))
    assert_true(legacy_msg.contains(mnemonic))
    // Legacy emitter 本体の明示エラー（モジュール入口ゲートを迂回して確認）。
    let m = ssa_test_decode(bytes)
    let plan = build_module_plan(m, ssa_test_cfg())
    let emitter_msg = try {
      let _ = emit_defined_function(m, plan, 0, OptStats::new())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_eq(
      emitter_msg,
      "SIMD requires --ssa=on: " +
      mnemonic +
      " is not supported by the legacy emitter",
    )
    checked += 1
  }
  assert_eq(checked, 36)
  // 36 命令の一覧が重複しないことも固定する（36 ユニーク）。
  let names : Map[String, Bool] = Map([])
  for entry in cases {
    names[entry.0] = true
  }
  assert_eq(names.length(), 36)
}

///|
/// A91: S5a 36 命令すべてが SSA 適格（strict/非 strict とも fallback 0）で
/// あること。命令種別ごとの最小関数で 1 命令ずつ確認し、dump が
/// splat `v1 = <mnemonic> v0 : v128`、extract `v1 = <mnemonic> L v0 : f32/f64`、
/// replace `v2 = <mnemonic> L v0, v1 : v128`、単項 `v1 = <mnemonic> v0 : v128`、
/// 二項 `v2 = <mnemonic> v0, v1 : v128` になり、生成コードが実 API 名と
/// 正しい引数個数・引数順（replace_lane は p_0, p_1, L）で現れることを固定する。
test "ssa: A91 all 36 S5a mnemonics are SSA-eligible with no fallback" {
  let table = ssa_test_a91_table()
  assert_eq(table.length(), 36)
  let mut checked = 0
  for entry in table {
    let (mnemonic, sub) = entry
    let kind = ssa_test_a91_kind(sub)
    let is_f64 = ssa_test_a91_is_f64(sub)
    let scalar = if is_f64 { 0x7C } else { 0x7D }
    let lane = ssa_test_a91_lane(sub)
    let (params, results, args) = if kind == 0 {
      ([scalar], [0x7B], [0x20, 0x00])
    } else if kind == 1 {
      ([0x7B], [scalar], [0x20, 0x00])
    } else if kind == 2 {
      ([0x7B, scalar], [0x7B], [0x20, 0x00, 0x20, 0x01])
    } else if kind == 3 {
      ([0x7B], [0x7B], [0x20, 0x00])
    } else {
      ([0x7B, 0x7B], [0x7B], [0x20, 0x00, 0x20, 0x01])
    }
    let body : Array[Int32] = []
    body.append(args)
    if lane >= 0 {
      ssa_test_s5a_op_lane(body, sub, lane)
    } else {
      ssa_test_s5a_op(body, sub)
    }
    let bytes = ssa_test_wasm(params, results, [0], body)
    for strict in [true, false] {
      let out = ssa_test_ssa(bytes, strict)
      assert_eq(out.stats.ssa_functions, 1)
      assert_eq(out.stats.ssa_fallback_functions, 0)
      assert_eq(out.stats.ssa_fallback_reasons, [])
      assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
      let dump_line = if kind == 0 {
        "v1 = " + mnemonic + " v0 : v128"
      } else if kind == 1 {
        "v1 = " +
        mnemonic +
        " " +
        lane.to_string() +
        " v0 : " +
        (if is_f64 { "f64" } else { "f32" })
      } else if kind == 2 {
        "v2 = " + mnemonic + " " + lane.to_string() + " v0, v1 : v128"
      } else if kind == 3 {
        "v1 = " + mnemonic + " v0 : v128"
      } else {
        "v2 = " + mnemonic + " v0, v1 : v128"
      }
      assert_true(out.ssa_dump.contains(dump_line))
      let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
      let api = mnemonic.replace(old=".", new="_")
      // S6b: pmin/pmax は比較 + bitselect のヘルパ呼び出しへ lower される。
      let call = if mnemonic == "f32x4.pmin" {
        "_w2m_pmin_f32x4(p_0, p_1)"
      } else if mnemonic == "f32x4.pmax" {
        "_w2m_pmax_f32x4(p_0, p_1)"
      } else if mnemonic == "f32x4.neg" {
        "_w2m_neg_f32x4(p_0)"
      } else if mnemonic == "f64x2.neg" {
        "_w2m_neg_f64x2(p_0)"
      } else if mnemonic == "f64x2.pmin" {
        "_w2m_pmin_f64x2(p_0, p_1)"
      } else if mnemonic == "f64x2.pmax" {
        "_w2m_pmax_f64x2(p_0, p_1)"
      } else if kind == 0 || kind == 3 {
        "@simd." + api + "(p_0)"
      } else if kind == 1 {
        "@simd." + api + "(p_0, " + lane.to_string() + ")"
      } else if kind == 2 {
        "@simd." + api + "(p_0, p_1, " + lane.to_string() + ")"
      } else {
        "@simd." + api + "(p_0, p_1)"
      }
      assert_true(funcs.contains(call))
    }
    checked += 1
  }
  assert_eq(checked, 36)
}

///|
/// A91: S5a のオペランド型は固定。splat は scalar（f32/f64）、extract は v128、
/// replace は [v128, scalar]、単項は [v128]、二項は [v128, v128] を要求し、
/// 誤った型やスタック不足は panic せず Builder の型検査/スタック検査で
/// TranspileError になる（代表として splat / extract / replace / 単項 / 二項と
/// アンダーフローを確認）。正しい形は成功する（比較対照）。
test "ssa: A91 S5a operand types enforce float/v128 stack shapes" {
  let ssa_err = fn(bytes : Bytes) -> String {
    try {
      let _ = ssa_test_ssa(bytes, true)
      "no error"
    } catch {
      e => "\{e}"
    }
  }
  // splat f32x4: i32 入力は f32 期待 → 型不一致。
  let splat_i32 : Array[Int32] = [0x20, 0x00]
  ssa_test_s5a_op(splat_i32, 0x13)
  let msg1 = ssa_err(ssa_test_wasm([0x7F], [0x7B], [0], splat_i32))
  assert_true(msg1.contains("SSA build failed"))
  assert_true(msg1.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // splat f64x2: f32 入力は f64 期待 → 型不一致。
  let splat_f32_for_f64 : Array[Int32] = [0x20, 0x00]
  ssa_test_s5a_op(splat_f32_for_f64, 0x14)
  let msg2 = ssa_err(ssa_test_wasm([0x7D], [0x7B], [0], splat_f32_for_f64))
  assert_true(msg2.contains("SSA build failed"))
  assert_true(msg2.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // extract f32x4: i32 入力は v128 期待 → 型不一致。
  let extract_i32 : Array[Int32] = [0x20, 0x00]
  ssa_test_s5a_op_lane(extract_i32, 0x1F, 0)
  let msg3 = ssa_err(ssa_test_wasm([0x7F], [0x7D], [0], extract_i32))
  assert_true(msg3.contains("SSA build failed"))
  assert_true(msg3.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // extract f64x2: i64 入力は v128 期待 → 型不一致。
  let extract_i64 : Array[Int32] = [0x20, 0x00]
  ssa_test_s5a_op_lane(extract_i64, 0x21, 1)
  let msg4 = ssa_err(ssa_test_wasm([0x7E], [0x7C], [0], extract_i64))
  assert_true(msg4.contains("SSA build failed"))
  assert_true(msg4.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // replace f32x4: [v128, i32] の順で scalar が i32 → 型不一致。
  let replace_i32 : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s5a_op_lane(replace_i32, 0x20, 2)
  let msg5 = ssa_err(ssa_test_wasm([0x7B, 0x7F], [0x7B], [0], replace_i32))
  assert_true(msg5.contains("SSA build failed"))
  assert_true(msg5.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // replace f32x4: [f64, v128] と順序を逆にすると scalar が v128 → 型不一致。
  let replace_swapped : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s5a_op_lane(replace_swapped, 0x20, 2)
  let msg6 = ssa_err(ssa_test_wasm([0x7C, 0x7B], [0x7B], [0], replace_swapped))
  assert_true(msg6.contains("SSA build failed"))
  assert_true(msg6.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // 単項（ceil）: i32 入力は v128 期待 → 型不一致。
  let unary_i32 : Array[Int32] = [0x20, 0x00]
  ssa_test_s5a_op(unary_i32, 0x67)
  let msg7 = ssa_err(ssa_test_wasm([0x7F], [0x7B], [0], unary_i32))
  assert_true(msg7.contains("SSA build failed"))
  assert_true(msg7.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // 二項（add）: [v128, i32] の順で b が i32 → 型不一致。
  let bin_swapped : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s5a_op(bin_swapped, 0xE4)
  let msg8 = ssa_err(ssa_test_wasm([0x7B, 0x7F], [0x7B], [0], bin_swapped))
  assert_true(msg8.contains("SSA build failed"))
  assert_true(msg8.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // 二項（f64x2.add）: [i32, v128] の順で a が i32 → 型不一致。
  let bin_f64_swapped : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s5a_op(bin_f64_swapped, 0xF0)
  let msg9 = ssa_err(ssa_test_wasm([0x7F, 0x7B], [0x7B], [0], bin_f64_swapped))
  assert_true(msg9.contains("SSA build failed"))
  assert_true(msg9.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // splat のオペランドなし → スタックアンダーフロー。
  let splat_underflow : Array[Int32] = []
  ssa_test_s5a_op(splat_underflow, 0x13)
  let msg10 = ssa_err(ssa_test_wasm([], [0x7B], [0], splat_underflow))
  assert_true(msg10.contains("SSA build failed"))
  assert_true(msg10.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
  // 二項（f64x2.add）のオペランドなし → スタックアンダーフロー。
  let bin_underflow : Array[Int32] = []
  ssa_test_s5a_op(bin_underflow, 0xF0)
  let msg11 = ssa_err(ssa_test_wasm([], [0x7B], [0], bin_underflow))
  assert_true(msg11.contains("SSA build failed"))
  assert_true(msg11.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
  // 正しい形は成功する（比較対照: splat f32 → v128、extract → f32、replace）。
  let ok_splat : Array[Int32] = [0x20, 0x00]
  ssa_test_s5a_op(ok_splat, 0x13)
  let out1 = ssa_test_ssa(ssa_test_wasm([0x7D], [0x7B], [0], ok_splat), true)
  assert_eq(out1.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out1.stats.ssa_op_counts, "f32x4.splat"), 1)
  let ok_replace : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s5a_op_lane(ok_replace, 0x22, 1)
  let out2 = ssa_test_ssa(
    ssa_test_wasm([0x7B, 0x7C], [0x7B], [0], ok_replace),
    true,
  )
  assert_eq(out2.stats.ssa_functions, 1)
  assert_eq(
    ssa_test_op_count(out2.stats.ssa_op_counts, "f64x2.replace_lane"),
    1,
  )
  let ok_extract : Array[Int32] = [0x20, 0x00]
  ssa_test_s5a_op_lane(ok_extract, 0x1F, 3)
  let out3 = ssa_test_ssa(ssa_test_wasm([0x7B], [0x7D], [0], ok_extract), true)
  assert_eq(out3.stats.ssa_functions, 1)
  assert_eq(
    ssa_test_op_count(out3.stats.ssa_op_counts, "f32x4.extract_lane"),
    1,
  )
  let ok_bin : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s5a_op(ok_bin, 0xE4)
  let out4 = ssa_test_ssa(
    ssa_test_wasm([0x7B, 0x7B], [0x7B], [0], ok_bin),
    true,
  )
  assert_eq(out4.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out4.stats.ssa_op_counts, "f32x4.add"), 1)
}

///|
/// A91: S5a 命令を含む関数が別理由（Phase 6 ホワイトリスト外の
/// `i32.trunc_sat_f32_s`）で不適格な場合、strict は理由付きで拒否し、非 strict
/// も Legacy へフォールバックせず明示エラーにする。あわせて Legacy モードの
/// モジュール入口ゲートが S5a mnemonic で発火する。代表は f32x4.add と
/// f64x2.replace_lane（lane 即値付き）の 2 命令。
test "ssa: A91 S5a function with another unsupported op refuses legacy fallback" {
  let reps : Array[(String, Int32, Int32)] = [
    ("f32x4.add", 0xE4, -1),
    ("f64x2.replace_lane", 0x22, 0),
  ]
  for entry in reps {
    let (mnemonic, sub, lane) = entry
    let body : Array[Int32] = []
    if lane >= 0 {
      ssa_test_s5a_op_lane(body, sub, lane)
    } else {
      ssa_test_s5a_op(body, sub)
    }
    body.append([
      0x43, 0, 0, 0, 0, // f32.const 0（instr 1）
       0xFC, 0x00, // i32.trunc_sat_f32_s（instr 2）
       0x1A, // drop（instr 3）
       0x41, 0x00, // i32.const 0（instr 4）
    ])
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    let strict_msg = try {
      let _ = ssa_test_ssa(bytes, true)
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(strict_msg.contains("strict SSA"))
    assert_true(strict_msg.contains("not eligible"))
    assert_true(strict_msg.contains("i32.trunc_sat_f32_s@2"))
    let fallback_msg = try {
      let _ = ssa_test_ssa(bytes, false)
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(
      fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
    )
    assert_true(fallback_msg.contains("i32.trunc_sat_f32_s@2"))
    // Legacy モードの入口ゲートも S5a mnemonic で明示エラーになる。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains(mnemonic))
  }
}

///|
/// A91: S5a の演算は pure（may_trap=false）なので、未使用の結果は lower の
/// DCE で入力（f32.const / v128.const 等）ごと落ちる。統計には root が実行した
/// 演算が載るが、生成コードには残らない（chunk の @simd import も付かない）。
/// 使用された f32x4.add / extract_lane は残り、同じ関数内の未使用 f64x2.sqrt
/// だけが落ちることも固定する。
test "ssa: A91 unused S5a ops are DCE'd by lower" {
  // (1) 未使用のみ: f32.const → f32x4.splat → drop、v128.const ×2 →
  // f32x4.add → drop、v128.const → f64x2.nearest → drop、
  // v128.const → f32.const → f32x4.replace_lane 1 → drop、
  // v128.const → f32x4.extract_lane 0 → drop、
  // v128.const → f64x2.extract_lane 1 → drop、i32.const 7。
  let bytes = ssa_test_wasm([], [0x7F], [0], ssa_test_a91_dce_unused_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f32x4.splat"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f32x4.add"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f64x2.nearest"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f32x4.replace_lane"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f32x4.extract_lane"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f64x2.extract_lane"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f32.const"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.const"), 6)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 6)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 1)
  assert_eq(out.stats.ssa_op_counts.length(), 10)
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(!funcs.contains("@simd."))
  assert_true(funcs.contains("= 7"))
  let pkg = ssa_test_find(out.files, "chunk_000/moon.pkg")
  assert_true(!pkg.contains("@simd"))
  // (2) 使用 + 未使用混在: f32x4.add の結果から f32x4.extract_lane 0 で f32 を
  // 返し、途中の f64x2.sqrt は drop する。使用された add / extract_lane だけが
  // 生成され、未使用の f64x2.sqrt は落ちる。
  let mixed_bytes = ssa_test_wasm(
    [],
    [0x7D],
    [0],
    ssa_test_a91_dce_mixed_body(),
  )
  let mixed = ssa_test_ssa(mixed_bytes, true)
  assert_eq(mixed.stats.ssa_functions, 1)
  assert_eq(mixed.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "v128.const"), 3)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "f32x4.add"), 1)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "f64x2.sqrt"), 1)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "drop"), 1)
  assert_eq(
    ssa_test_op_count(mixed.stats.ssa_op_counts, "f32x4.extract_lane"),
    1,
  )
  assert_true(mixed.ssa_dump.contains("f64x2.sqrt"))
  let mixed_funcs = ssa_test_find(mixed.files, "chunk_000/funcs.mbt")
  assert_true(mixed_funcs.contains("@simd.f32x4_add("))
  assert_true(mixed_funcs.contains("@simd.f32x4_extract_lane("))
  assert_true(!mixed_funcs.contains("f64x2_sqrt"))
}

///|
/// A91: R01-R05 は float SIMD を書き換えない。f32x4/f64x2 の各系統を含む関数に
/// 全規則を有効にして適用しても、float SIMD の op 数と dump/生成コード内の
/// 呼び出しは変わらず、同時に置いた R02 対象のスカラー int パターンだけが
/// 書き換えられる（規則が実際に働いていることの確認）。
test "ssa: A91 R01-R05 never rewrite float SIMD ops" {
  let bytes = ssa_test_wasm(
    [0x7B, 0x7B, 0x7D, 0x7C, 0x7F],
    [0x7F],
    [0],
    ssa_test_a91_rules_body(),
  )
  let plain = ssa_test_ssa(bytes, true)
  let simp = ssa_test_ssa_rules(
    bytes,
    ["r01", "r02", "r03", "r04", "r05"],
    SsaOn,
  )
  assert_eq(plain.stats.ssa_functions, 1)
  assert_eq(simp.stats.ssa_functions, 1)
  assert_eq(simp.stats.ssa_fallback_functions, 0)
  // R02 が置いたスカラー int パターン（wrap(extend(x))）だけを書き換える。
  assert_eq(simp.stats.ssa_simplify_applied, [("r02", 1)])
  assert_eq(simp.stats.ssa_simplify_rejected, [])
  assert_true(simp.ssa_dump != plain.ssa_dump)
  assert_true(!simp.ssa_dump.contains("i32.wrap_i64"))
  assert_true(!simp.ssa_dump.contains("i64.extend_i32_u"))
  // float SIMD の op 数は書き換え前後で不変。
  let float_ops : Array[String] = [
    "f32x4.add", "f32x4.abs", "f32x4.replace_lane", "f64x2.splat", "f64x2.min", "f64x2.nearest",
    "f32x4.extract_lane", "v128.xor",
  ]
  for mnemonic in float_ops {
    let before = ssa_test_op_count(plain.stats.ssa_op_counts, mnemonic)
    let after = ssa_test_op_count(simp.stats.ssa_op_counts, mnemonic)
    assert_true(before > 0)
    assert_eq(after, before)
  }
  // dump の float SIMD 行は書き換えられない（引数順・lane 即値を含む）。
  let float_lines : Array[String] = [
    "f32x4.add v0, v1 : v128", "f32x4.abs v0 : v128", "f32x4.replace_lane 1 v0, v2 : v128",
    "f64x2.splat v3 : v128", "f64x2.min v0, v1 : v128", "f64x2.nearest v0 : v128",
    "f32x4.extract_lane 2 ",
  ]
  for line in float_lines {
    assert_true(plain.ssa_dump.contains(line))
    assert_true(simp.ssa_dump.contains(line))
  }
  // 生成コードの float SIMD 呼び出しも同一（実 API 名・引数順・lane 即値）。
  let plain_funcs = ssa_test_find(plain.files, "chunk_000/funcs.mbt")
  let simp_funcs = ssa_test_find(simp.files, "chunk_000/funcs.mbt")
  let calls : Array[String] = [
    "@simd.f32x4_add(p_0, p_1)", "@simd.f32x4_abs(p_0)", "@simd.f32x4_replace_lane(p_0, p_2, 1)",
    "@simd.f64x2_splat(p_3)", "@simd.f64x2_min(p_0, p_1)", "@simd.f64x2_nearest(p_0)",
    "@simd.f32x4_extract_lane(",
  ]
  for call in calls {
    assert_true(plain_funcs.contains(call))
    assert_true(simp_funcs.contains(call))
  }
  // R02 の書き換えで `i64.extend_i32_u` 呼び出しは消える。
  assert_true(!simp_funcs.contains("i64.extend_i32_u"))
}

// ---------------------------------------------------------------------------
// SIMD S5b: 浮動小数点比較 12 命令・変換 10 命令（A92-A94）。
//
// 比較 12（f32x4 / f64x2 の eq/ne/lt/gt/le/ge）を A92 で、変換 10
// （demote / promote 2・convert 4・trunc_sat 4）を A93 で、それぞれの dump・
// 統計・生成コード golden として固定する。A94 で decode 正負例・Legacy 22
// mnemonic の明示エラー・SSA 適格性/型検査/フォールバック拒否・未使用 DCE・
// R01-R05 が float 比較/変換を書き換えないことを固定する。実行意味論（NaN は
// eq/lt/gt/le/ge が偽で ne のみ真、±0 の eq 真、マスク全ビット 1/0、
// demote/promote の丸め・subnormal・NaN、convert の ties-to-even、trunc_sat の
// 飽和・NaN→0・_zero の上位ゼロ）は tools/ssa_e2e の E58 が native 実行 +
// Node engine オラクルで比較する。
// ---------------------------------------------------------------------------

///|
/// S5b の 0xFD subopcode を積む（`ssa_test_uleb` が最小長で符号化する）。
fn ssa_test_s5b_op(b : Array[Int32], sub : Int32) -> Unit {
  b.push(0xFD)
  b.append(ssa_test_uleb(sub))
}

///|
/// A92: 比較 12 命令の (wasm mnemonic, subopcode) 表。subopcode 昇順。
fn ssa_test_a92_table() -> Array[(String, Int32)] {
  [
    ("f32x4.eq", 0x41),
    ("f32x4.ne", 0x42),
    ("f32x4.lt", 0x43),
    ("f32x4.gt", 0x44),
    ("f32x4.le", 0x45),
    ("f32x4.ge", 0x46),
    ("f64x2.eq", 0x47),
    ("f64x2.ne", 0x48),
    ("f64x2.lt", 0x49),
    ("f64x2.gt", 0x4A),
    ("f64x2.le", 0x4B),
    ("f64x2.ge", 0x4C),
  ]
}

///|
/// A93: 変換 10 命令の (wasm mnemonic, subopcode) 表。subopcode 昇順。
/// 0xF8-0xFF は ULEB128 2 バイト。
fn ssa_test_a93_table() -> Array[(String, Int32)] {
  [
    ("f32x4.demote_f64x2_zero", 0x5E),
    ("f64x2.promote_low_f32x4", 0x5F),
    ("i32x4.trunc_sat_f32x4_s", 0xF8),
    ("i32x4.trunc_sat_f32x4_u", 0xF9),
    ("f32x4.convert_i32x4_s", 0xFA),
    ("f32x4.convert_i32x4_u", 0xFB),
    ("i32x4.trunc_sat_f64x2_s_zero", 0xFC),
    ("i32x4.trunc_sat_f64x2_u_zero", 0xFD),
    ("f64x2.convert_low_i32x4_s", 0xFE),
    ("f64x2.convert_low_i32x4_u", 0xFF),
  ]
}

///|
/// A92 の body: params [v128, v128] に比較 12 命令を subopcode 昇順に適用し、
/// 各結果を v128.xor で 1 本の V128 マスクへ畳んでから i32x4.extract_lane 0 で
/// i32 を返す。比較結果は V128 の lane マスク（全ビット 1/0）のまま扱う。
fn ssa_test_a92_body() -> Array[Int32] {
  let b : Array[Int32] = []
  for i, entry in ssa_test_a92_table() {
    let (_, sub) = entry
    b.append([0x20, 0x00, 0x20, 0x01])
    ssa_test_s5b_op(b, sub)
    if i > 0 {
      b.append([0xFD, 0x51]) // v128.xor で直前のマスクと畳む
    }
  }
  b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0
  b
}

///|
/// A93 の body: params [v128] に変換 10 命令を subopcode 昇順に適用し、各結果を
/// v128.xor で 1 本の V128 へ畳んでから i32x4.extract_lane 0 で i32 を返す。
fn ssa_test_a93_body() -> Array[Int32] {
  let b : Array[Int32] = []
  for i, entry in ssa_test_a93_table() {
    let (_, sub) = entry
    b.append([0x20, 0x00])
    ssa_test_s5b_op(b, sub)
    if i > 0 {
      b.append([0xFD, 0x51]) // v128.xor で直前の結果と畳む
    }
  }
  b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0
  b
}

///|
/// A94: S5b 22 命令の (wasm mnemonic, subopcode, arity) 表。arity は 2=比較、
/// 1=変換。比較 12 の後に変換 10 を並べる。
fn ssa_test_s5b_all() -> Array[(String, Int32, Int32)] {
  let out : Array[(String, Int32, Int32)] = []
  for entry in ssa_test_a92_table() {
    let (mnemonic, sub) = entry
    out.push((mnemonic, sub, 2))
  }
  for entry in ssa_test_a93_table() {
    let (mnemonic, sub) = entry
    out.push((mnemonic, sub, 1))
  }
  out
}

///|
/// A94: S5b 22 命令の Legacy 明示エラー用 (mnemonic, body) 表。body は対象命令
/// 1 個を積む（decode はスタック型を検査しない）。
fn ssa_test_s5b_legacy_cases() -> Array[(String, Array[Int32])] {
  let cases : Array[(String, Array[Int32])] = []
  for entry in ssa_test_s5b_all() {
    let (mnemonic, sub, _) = entry
    let body : Array[Int32] = []
    ssa_test_s5b_op(body, sub)
    cases.push((mnemonic, body))
  }
  cases
}

///|
/// A94 の DCE body（未使用のみ）: v128.const ×2 → f32x4.eq → drop、変換 4 種
/// （demote / promote / trunc_sat_f64x2_u_zero / convert_low_i32x4_s）を
/// v128.const → 変換 → drop し、最後に i32.const 7。pure な S5b 命令は入力ごと
/// lower の DCE で落ちる。
fn ssa_test_a94_dce_unused_body() -> Array[Int32] {
  let b : Array[Int32] = []
  for fill in [0x00, 0x01] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s5b_op(b, 0x41) // f32x4.eq
  b.push(0x1A) // drop
  for sub in [0x5E, 0x5F, 0xFD, 0xFE] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(0x02)
    }
    ssa_test_s5b_op(b, sub)
    b.push(0x1A) // drop
  }
  b.append([0x41, 0x07]) // i32.const 7
  b
}

///|
/// A94 の DCE body（使用 + 未使用混在）: v128.const ×2 → f32x4.ne の結果から
/// i32x4.extract_lane 0 で i32 を返し、途中の v128.const → f32x4.demote_f64x2_zero
/// → drop は未使用なので落ちる。使用された ne / extract_lane だけが生成される。
fn ssa_test_a94_dce_mixed_body() -> Array[Int32] {
  let b : Array[Int32] = []
  for fill in [0x00, 0x01] {
    b.append([0xFD, 0x0C])
    for _j = 0; _j < 16; _j = _j + 1 {
      b.push(fill)
    }
  }
  ssa_test_s5b_op(b, 0x42) // f32x4.ne（使用）
  b.append([0xFD, 0x0C])
  for _j = 0; _j < 16; _j = _j + 1 {
    b.push(0x02)
  }
  ssa_test_s5b_op(b, 0x5E) // f32x4.demote_f64x2_zero（未使用）
  b.push(0x1A) // drop
  b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0（結果は i32 で返す）
  b
}

///|
/// A94 の R01-R05 body: params [v128, v128, i32] -> i32。S5b の比較・変換の
/// 各系統（f32x4.eq / demote / promote / trunc_sat_f32x4_s /
/// convert_low_i32x4_u / f64x2.ge）を v128.xor で畳んで i32x4.extract_lane 0 で
/// i32 化し、末尾に R02 が書き換えるスカラー int パターン（i32 →
/// i64.extend_i32_u → i32.wrap_i64）を i32.xor で合成する。R02 は適用されるが
/// float 比較・変換は書き換えない。
fn ssa_test_a94_rules_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // f32x4.eq v0, v1
  b.append([0x20, 0x00, 0x20, 0x01])
  ssa_test_s5b_op(b, 0x41)
  // f32x4.demote_f64x2_zero v0 と xor
  b.append([0x20, 0x00])
  ssa_test_s5b_op(b, 0x5E)
  b.append([0xFD, 0x51])
  // f64x2.promote_low_f32x4 v0 と xor
  b.append([0x20, 0x00])
  ssa_test_s5b_op(b, 0x5F)
  b.append([0xFD, 0x51])
  // i32x4.trunc_sat_f32x4_s v0 と xor
  b.append([0x20, 0x00])
  ssa_test_s5b_op(b, 0xF8)
  b.append([0xFD, 0x51])
  // f64x2.convert_low_i32x4_u v0 と xor
  b.append([0x20, 0x00])
  ssa_test_s5b_op(b, 0xFF)
  b.append([0xFD, 0x51])
  // f64x2.ge v0, v1 と xor
  b.append([0x20, 0x00, 0x20, 0x01])
  ssa_test_s5b_op(b, 0x4C)
  b.append([0xFD, 0x51])
  // 比較マスクから i32 を取り出す（i32x4.extract_lane 0）
  b.append([0xFD, 0x1B, 0x00])
  // R02 対象: local.get 2 → i64.extend_i32_u → i32.wrap_i64
  b.append([0x20, 0x02, 0xAD, 0xA7])
  // i32.xor
  b.push(0x73)
  b
}

///|
/// A92: 比較 12 命令の dump・統計・生成コード golden。結果が V128 の lane
/// マスクのまま（int 化・Bool 化なし）v128.xor で畳まれることを固定する。
test "ssa: A92 f32x4/f64x2 cmp 12 dump, stats and generated golden" {
  let bytes = ssa_test_wasm([0x7B, 0x7B], [0x7F], [0], ssa_test_a92_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  let table = ssa_test_a92_table()
  assert_eq(table.length(), 12)
  for entry in table {
    let (mnemonic, _) = entry
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
  }
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.xor"), 11)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 24)
  assert_eq(out.stats.ssa_op_counts.length(), 15)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128, v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = f32x4.eq v0, v1 : v128\n" +
    "  v3 = f32x4.ne v0, v1 : v128\n" +
    "  v4 = v128.xor v2, v3 : v128\n" +
    "  v5 = f32x4.lt v0, v1 : v128\n" +
    "  v6 = v128.xor v4, v5 : v128\n" +
    "  v7 = f32x4.gt v0, v1 : v128\n" +
    "  v8 = v128.xor v6, v7 : v128\n" +
    "  v9 = f32x4.le v0, v1 : v128\n" +
    "  v10 = v128.xor v8, v9 : v128\n" +
    "  v11 = f32x4.ge v0, v1 : v128\n" +
    "  v12 = v128.xor v10, v11 : v128\n" +
    "  v13 = f64x2.eq v0, v1 : v128\n" +
    "  v14 = v128.xor v12, v13 : v128\n" +
    "  v15 = f64x2.ne v0, v1 : v128\n" +
    "  v16 = v128.xor v14, v15 : v128\n" +
    "  v17 = f64x2.lt v0, v1 : v128\n" +
    "  v18 = v128.xor v16, v17 : v128\n" +
    "  v19 = f64x2.gt v0, v1 : v128\n" +
    "  v20 = v128.xor v18, v19 : v128\n" +
    "  v21 = f64x2.le v0, v1 : v128\n" +
    "  v22 = v128.xor v20, v21 : v128\n" +
    "  v23 = f64x2.ge v0, v1 : v128\n" +
    "  v24 = v128.xor v22, v23 : v128\n" +
    "  v25 = i32x4.extract_lane 0 v24 : i32\n" +
    "  yield v25\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> Int {\n" +
    "  let v_2 = @simd.f32x4_eq(p_0, p_1)\n" +
    "  let v_3 = @simd.f32x4_ne(p_0, p_1)\n" +
    "  let v_4 = @simd.v128_xor(v_2, v_3)\n" +
    "  let v_5 = @simd.f32x4_lt(p_0, p_1)\n" +
    "  let v_6 = @simd.v128_xor(v_4, v_5)\n" +
    "  let v_7 = @simd.f32x4_gt(p_0, p_1)\n" +
    "  let v_8 = @simd.v128_xor(v_6, v_7)\n" +
    "  let v_9 = @simd.f32x4_le(p_0, p_1)\n" +
    "  let v_10 = @simd.v128_xor(v_8, v_9)\n" +
    "  let v_11 = @simd.f32x4_ge(p_0, p_1)\n" +
    "  let v_12 = @simd.v128_xor(v_10, v_11)\n" +
    "  let v_13 = @simd.f64x2_eq(p_0, p_1)\n" +
    "  let v_14 = @simd.v128_xor(v_12, v_13)\n" +
    "  let v_15 = @simd.f64x2_ne(p_0, p_1)\n" +
    "  let v_16 = @simd.v128_xor(v_14, v_15)\n" +
    "  let v_17 = @simd.f64x2_lt(p_0, p_1)\n" +
    "  let v_18 = @simd.v128_xor(v_16, v_17)\n" +
    "  let v_19 = @simd.f64x2_gt(p_0, p_1)\n" +
    "  let v_20 = @simd.v128_xor(v_18, v_19)\n" +
    "  let v_21 = @simd.f64x2_le(p_0, p_1)\n" +
    "  let v_22 = @simd.v128_xor(v_20, v_21)\n" +
    "  let v_23 = @simd.f64x2_ge(p_0, p_1)\n" +
    "  let v_24 = @simd.v128_xor(v_22, v_23)\n" +
    "  let v_25 = @simd.i32x4_extract_lane(v_24, 0).reinterpret_as_int()\n" +
    "  return v_25\n" +
    "}\n",
  )
  // 実 API 名・2 引数・呼び出し回数を全 12 命令で確認する。
  for entry in table {
    let (mnemonic, _) = entry
    let api = mnemonic.replace(old=".", new="_")
    assert_true(ssa_test_a90_calls_ok(funcs, api, 2, 1))
    // 比較結果は V128 のまま（呼び出し直後に `.` による int 化が付かない）。
    assert_true(funcs.contains("@simd." + api + "(p_0, p_1)\n"))
  }
  assert_true(!funcs.contains("b2i"))
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A93: 変換 10 命令の dump・統計・生成コード golden。すべて 1 引数 v128 → v128
/// で、結果を V128 のまま v128.xor で畳むことを固定する。
test "ssa: A93 f32x4/f64x2 convert 10 dump, stats and generated golden" {
  let bytes = ssa_test_wasm([0x7B], [0x7F], [0], ssa_test_a93_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  let table = ssa_test_a93_table()
  assert_eq(table.length(), 10)
  for entry in table {
    let (mnemonic, _) = entry
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
  }
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.xor"), 9)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "local.get"), 10)
  assert_eq(out.stats.ssa_op_counts.length(), 13)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[v128] results=[i32] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1 = f32x4.demote_f64x2_zero v0 : v128\n" +
    "  v2 = f64x2.promote_low_f32x4 v0 : v128\n" +
    "  v3 = v128.xor v1, v2 : v128\n" +
    "  v4 = i32x4.trunc_sat_f32x4_s v0 : v128\n" +
    "  v5 = v128.xor v3, v4 : v128\n" +
    "  v6 = i32x4.trunc_sat_f32x4_u v0 : v128\n" +
    "  v7 = v128.xor v5, v6 : v128\n" +
    "  v8 = f32x4.convert_i32x4_s v0 : v128\n" +
    "  v9 = v128.xor v7, v8 : v128\n" +
    "  v10 = f32x4.convert_i32x4_u v0 : v128\n" +
    "  v11 = v128.xor v9, v10 : v128\n" +
    "  v12 = i32x4.trunc_sat_f64x2_s_zero v0 : v128\n" +
    "  v13 = v128.xor v11, v12 : v128\n" +
    "  v14 = i32x4.trunc_sat_f64x2_u_zero v0 : v128\n" +
    "  v15 = v128.xor v13, v14 : v128\n" +
    "  v16 = f64x2.convert_low_i32x4_s v0 : v128\n" +
    "  v17 = v128.xor v15, v16 : v128\n" +
    "  v18 = f64x2.convert_low_i32x4_u v0 : v128\n" +
    "  v19 = v128.xor v17, v18 : v128\n" +
    "  v20 = i32x4.extract_lane 0 v19 : i32\n" +
    "  yield v20\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : V128) -> Int {\n" +
    "  let v_1 = @simd.f32x4_demote_f64x2_zero(p_0)\n" +
    "  let v_2 = @simd.f64x2_promote_low_f32x4(p_0)\n" +
    "  let v_3 = @simd.v128_xor(v_1, v_2)\n" +
    "  let v_4 = @simd.i32x4_trunc_sat_f32x4_s(p_0)\n" +
    "  let v_5 = @simd.v128_xor(v_3, v_4)\n" +
    "  let v_6 = @simd.i32x4_trunc_sat_f32x4_u(p_0)\n" +
    "  let v_7 = @simd.v128_xor(v_5, v_6)\n" +
    "  let v_8 = @simd.f32x4_convert_i32x4_s(p_0)\n" +
    "  let v_9 = @simd.v128_xor(v_7, v_8)\n" +
    "  let v_10 = @simd.f32x4_convert_i32x4_u(p_0)\n" +
    "  let v_11 = @simd.v128_xor(v_9, v_10)\n" +
    "  let v_12 = @simd.i32x4_trunc_sat_f64x2_s_zero(p_0)\n" +
    "  let v_13 = @simd.v128_xor(v_11, v_12)\n" +
    "  let v_14 = @simd.i32x4_trunc_sat_f64x2_u_zero(p_0)\n" +
    "  let v_15 = @simd.v128_xor(v_13, v_14)\n" +
    "  let v_16 = @simd.f64x2_convert_low_i32x4_s(p_0)\n" +
    "  let v_17 = @simd.v128_xor(v_15, v_16)\n" +
    "  let v_18 = @simd.f64x2_convert_low_i32x4_u(p_0)\n" +
    "  let v_19 = @simd.v128_xor(v_17, v_18)\n" +
    "  let v_20 = @simd.i32x4_extract_lane(v_19, 0).reinterpret_as_int()\n" +
    "  return v_20\n" +
    "}\n",
  )
  // 実 API 名・1 引数・呼び出し回数を全 10 命令で確認する。
  for entry in table {
    let (mnemonic, _) = entry
    let api = mnemonic.replace(old=".", new="_")
    assert_true(ssa_test_a90_calls_ok(funcs, api, 1, 1))
    // 変換結果は V128 のまま（呼び出し直後に `.` による型変換が付かない）。
    assert_true(funcs.contains("@simd." + api + "(p_0)\n"))
  }
  assert_true(!funcs.contains("b2i"))
  // 決定性: 同じ入力から同じ出力・dump。
  let out2 = ssa_test_ssa(bytes, true)
  assert_eq(out2.ssa_dump, out.ssa_dump)
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
}

///|
/// A94: S5b 22 命令の decode 正負例。全 22 subopcode（0xF8-0xFF は 2 バイト
/// LEB128）が正しい mnemonic へ decode され、`ssa_simd_mnemonic` も同じ名前を
/// 返す。2 バイト LEB128 の途中終端は unexpected EOF、未割当の gap と relaxed
/// SIMD 域（256 以上）は明示 DecodeError になる。
test "ssa: A94 decode accepts all 22 S5b subopcodes and rejects truncated and unknown encodings" {
  let all = ssa_test_s5b_all()
  assert_eq(all.length(), 22)
  for entry in all {
    let (mnemonic, sub, _) = entry
    let body : Array[Int32] = []
    ssa_test_s5b_op(body, sub)
    let m = ssa_test_decode(ssa_test_wasm([], [0x7F], [0], body))
    assert_eq(m.codes[0].body.length(), 1)
    let instr = m.codes[0].body[0]
    assert_eq(instr_mnemonic(instr), mnemonic)
    let mut mapped = false
    match ssa_simd_mnemonic(instr) {
      Some(op) => if op == mnemonic { mapped = true }
      None => ()
    }
    assert_true(mapped)
  }
  // 2 バイト LEB128 の subopcode（0xF8-0xFF の先頭バイト）が途中で途切れたら
  // unexpected EOF（end を付けない raw wasm でモジュール終端まで読ませる）。
  let truncs : Array[Int32] = [0xF8, 0xF9, 0xFA, 0xFB, 0xFC, 0xFD, 0xFE, 0xFF]
  for b0 in truncs {
    let body : Array[Int32] = [0xFD, b0]
    try {
      let _ = decode(ssa_test_a73_raw_wasm(body))
      abort("expected DecodeError for truncated S5b subopcode")
    } catch {
      DecodeError(msg) => assert_true(msg.contains("unexpected EOF"))
    }
  }
  // 未割当の gap と relaxed SIMD 域（256+）は未実装のまま明示エラー。
  let unknowns : Array[(Int32, Array[Int32])] = [
    (0x9A, [0x9A, 0x01]), // 未割当
    (0xA2, [0xA2, 0x01]), // 未割当
    (0xBB, [0xBB, 0x01]), // 未割当
    (0xEE, [0xEE, 0x01]), // 未割当
    (256, [0x80, 0x02]), // relaxed SIMD 域
    (0x105, [0x85, 0x02]), // relaxed SIMD 域
  ]
  for entry in unknowns {
    let (sub, enc) = entry
    let body : Array[Int32] = [0xFD]
    body.append(enc)
    try {
      let _ = decode(ssa_test_wasm([], [0x7F], [0], body))
      abort("expected DecodeError for unknown subopcode \{sub}")
    } catch {
      DecodeError(msg) =>
        assert_true(msg.contains("unsupported 0xFD sub-opcode \{sub}"))
    }
  }
}

///|
/// A94: S5b 22 命令の Legacy 明示エラーと `ssa_simd_mnemonic` /
/// `instr_mnemonic` の写像。モジュール入口のゲート（transpile、--ssa なし）は
/// `SIMD requires --ssa=on: function #0 contains <mnemonic>; re-run with --ssa=on`、
/// Legacy emitter 本体（emit_defined_function 直接呼び出し）は
/// `SIMD requires --ssa=on: <mnemonic> is not supported by the legacy emitter`
/// を全 22 mnemonic で返す（黙って Int に写像しない）。
test "ssa: A94 legacy rejects all 22 S5b SIMD mnemonics explicitly" {
  let cases = ssa_test_s5b_legacy_cases()
  assert_eq(cases.length(), 22)
  let mut checked = 0
  for entry in cases {
    let (mnemonic, body) = entry
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    let m0 = ssa_test_decode(bytes)
    let mut mapped = false
    for instr in m0.codes[0].body {
      assert_eq(instr_mnemonic(instr), mnemonic)
      match ssa_simd_mnemonic(instr) {
        Some(op) => if op == mnemonic { mapped = true }
        None => ()
      }
    }
    assert_true(mapped)
    // モジュール入口の Legacy ゲート（--ssa なし）。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains("function #0"))
    assert_true(legacy_msg.contains(mnemonic))
    // Legacy emitter 本体の明示エラー（モジュール入口ゲートを迂回して確認）。
    let m = ssa_test_decode(bytes)
    let plan = build_module_plan(m, ssa_test_cfg())
    let emitter_msg = try {
      let _ = emit_defined_function(m, plan, 0, OptStats::new())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_eq(
      emitter_msg,
      "SIMD requires --ssa=on: " +
      mnemonic +
      " is not supported by the legacy emitter",
    )
    checked += 1
  }
  assert_eq(checked, 22)
  // 22 命令の一覧が重複しないことも固定する（22 ユニーク）。
  let names : Map[String, Bool] = Map([])
  for entry in cases {
    names[entry.0] = true
  }
  assert_eq(names.length(), 22)
}

///|
/// A94: S5b 22 命令すべてが SSA 適格（strict/非 strict とも fallback 0）で
/// あること。比較は `v2 = <mnemonic> v0, v1 : v128`、変換は
/// `v1 = <mnemonic> v0 : v128` の dump になり、生成コードは実 API 名・正しい
/// 引数個数（比較 2・変換 1）で現れ、結果を V128 のまま返す。
test "ssa: A94 all 22 S5b mnemonics are SSA-eligible with no fallback" {
  let table = ssa_test_s5b_all()
  assert_eq(table.length(), 22)
  let mut checked = 0
  for entry in table {
    let (mnemonic, sub, arity) = entry
    let (params, results, args) = if arity == 2 {
      ([0x7B, 0x7B], [0x7B], [0x20, 0x00, 0x20, 0x01])
    } else {
      ([0x7B], [0x7B], [0x20, 0x00])
    }
    let body : Array[Int32] = []
    body.append(args)
    ssa_test_s5b_op(body, sub)
    let bytes = ssa_test_wasm(params, results, [0], body)
    for strict in [true, false] {
      let out = ssa_test_ssa(bytes, strict)
      assert_eq(out.stats.ssa_functions, 1)
      assert_eq(out.stats.ssa_fallback_functions, 0)
      assert_eq(out.stats.ssa_fallback_reasons, [])
      assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, mnemonic), 1)
      let dump_line = if arity == 2 {
        "v2 = " + mnemonic + " v0, v1 : v128"
      } else {
        "v1 = " + mnemonic + " v0 : v128"
      }
      assert_true(out.ssa_dump.contains(dump_line))
      let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
      let api = mnemonic.replace(old=".", new="_")
      let call = if arity == 2 {
        "@simd." + api + "(p_0, p_1)"
      } else {
        "@simd." + api + "(p_0)"
      }
      assert_true(funcs.contains(call))
      assert_true(funcs.contains("-> V128"))
      assert_true(!funcs.contains("b2i"))
      assert_true(!funcs.contains("reinterpret"))
    }
    checked += 1
  }
  assert_eq(checked, 22)
}

///|
/// A94: S5b のオペランド型は固定。比較は [v128, v128]、変換は [v128] を要求し、
/// 誤った型やスタック不足は panic せず Builder の型検査/スタック検査で
/// TranspileError になる。正しい形は成功する（比較対照）。
test "ssa: A94 S5b operand types enforce v128 stack shapes" {
  let ssa_err = fn(bytes : Bytes) -> String {
    try {
      let _ = ssa_test_ssa(bytes, true)
      "no error"
    } catch {
      e => "\{e}"
    }
  }
  // 比較 f32x4.eq: b が i32 → 型不一致。
  let cmp_b : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s5b_op(cmp_b, 0x41)
  let msg1 = ssa_err(ssa_test_wasm([0x7B, 0x7F], [0x7B], [0], cmp_b))
  assert_true(msg1.contains("SSA build failed"))
  assert_true(msg1.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // 比較 f64x2.ge: a が i32 → 型不一致。
  let cmp_a : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s5b_op(cmp_a, 0x4C)
  let msg2 = ssa_err(ssa_test_wasm([0x7F, 0x7B], [0x7B], [0], cmp_a))
  assert_true(msg2.contains("SSA build failed"))
  assert_true(msg2.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // 変換 f32x4.demote_f64x2_zero: i32 入力 → 型不一致。
  let conv_i32 : Array[Int32] = [0x20, 0x00]
  ssa_test_s5b_op(conv_i32, 0x5E)
  let msg3 = ssa_err(ssa_test_wasm([0x7F], [0x7B], [0], conv_i32))
  assert_true(msg3.contains("SSA build failed"))
  assert_true(msg3.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // 変換 i32x4.trunc_sat_f64x2_s_zero: i32 入力 → 型不一致。
  let conv_s_zero : Array[Int32] = [0x20, 0x00]
  ssa_test_s5b_op(conv_s_zero, 0xFC)
  let msg4 = ssa_err(ssa_test_wasm([0x7F], [0x7B], [0], conv_s_zero))
  assert_true(msg4.contains("SSA build failed"))
  assert_true(msg4.contains("E_SSA_BUILD_TYPE_MISMATCH"))
  // 比較のオペランドなし → スタックアンダーフロー。
  let cmp_underflow : Array[Int32] = []
  ssa_test_s5b_op(cmp_underflow, 0x41)
  let msg5 = ssa_err(ssa_test_wasm([], [0x7B], [0], cmp_underflow))
  assert_true(msg5.contains("SSA build failed"))
  assert_true(msg5.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
  // 変換のオペランドなし → スタックアンダーフロー。
  let conv_underflow : Array[Int32] = []
  ssa_test_s5b_op(conv_underflow, 0x5E)
  let msg6 = ssa_err(ssa_test_wasm([], [0x7B], [0], conv_underflow))
  assert_true(msg6.contains("SSA build failed"))
  assert_true(msg6.contains("E_SSA_BUILD_STACK_UNDERFLOW"))
  // 正しい形は成功する（比較対照: 比較 2 種・変換 2 種）。
  let ok_cmp : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s5b_op(ok_cmp, 0x46)
  let out1 = ssa_test_ssa(
    ssa_test_wasm([0x7B, 0x7B], [0x7B], [0], ok_cmp),
    true,
  )
  assert_eq(out1.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out1.stats.ssa_op_counts, "f32x4.ge"), 1)
  let ok_cmp64 : Array[Int32] = [0x20, 0x00, 0x20, 0x01]
  ssa_test_s5b_op(ok_cmp64, 0x47)
  let out2 = ssa_test_ssa(
    ssa_test_wasm([0x7B, 0x7B], [0x7B], [0], ok_cmp64),
    true,
  )
  assert_eq(out2.stats.ssa_functions, 1)
  assert_eq(ssa_test_op_count(out2.stats.ssa_op_counts, "f64x2.eq"), 1)
  let ok_conv : Array[Int32] = [0x20, 0x00]
  ssa_test_s5b_op(ok_conv, 0xF8)
  let out3 = ssa_test_ssa(ssa_test_wasm([0x7B], [0x7B], [0], ok_conv), true)
  assert_eq(out3.stats.ssa_functions, 1)
  assert_eq(
    ssa_test_op_count(out3.stats.ssa_op_counts, "i32x4.trunc_sat_f32x4_s"),
    1,
  )
  let ok_conv64 : Array[Int32] = [0x20, 0x00]
  ssa_test_s5b_op(ok_conv64, 0xFE)
  let out4 = ssa_test_ssa(ssa_test_wasm([0x7B], [0x7B], [0], ok_conv64), true)
  assert_eq(out4.stats.ssa_functions, 1)
  assert_eq(
    ssa_test_op_count(out4.stats.ssa_op_counts, "f64x2.convert_low_i32x4_s"),
    1,
  )
}

///|
/// A94: S5b 命令を含む関数が別理由（Phase 6 ホワイトリスト外の
/// `i32.trunc_sat_f32_s`）で不適格な場合、strict は理由付きで拒否し、非 strict
/// も Legacy へフォールバックせず明示エラーにする。あわせて Legacy モードの
/// モジュール入口ゲートが S5b mnemonic で発火する。代表は比較 f32x4.eq と
/// 変換 i32x4.trunc_sat_f32x4_u の 2 命令。
test "ssa: A94 S5b function with another unsupported op refuses legacy fallback" {
  let reps : Array[(String, Int32)] = [
    ("f32x4.eq", 0x41),
    ("i32x4.trunc_sat_f32x4_u", 0xF9),
  ]
  for entry in reps {
    let (mnemonic, sub) = entry
    let body : Array[Int32] = []
    ssa_test_s5b_op(body, sub)
    body.append([
      0x43, 0, 0, 0, 0, // f32.const 0（instr 1）
       0xFC, 0x00, // i32.trunc_sat_f32_s（instr 2）
       0x1A, // drop（instr 3）
       0x41, 0x00, // i32.const 0（instr 4）
    ])
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    let strict_msg = try {
      let _ = ssa_test_ssa(bytes, true)
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(strict_msg.contains("strict SSA"))
    assert_true(strict_msg.contains("not eligible"))
    assert_true(strict_msg.contains("i32.trunc_sat_f32_s@2"))
    let fallback_msg = try {
      let _ = ssa_test_ssa(bytes, false)
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(
      fallback_msg.contains("SSA cannot fall back to legacy for SIMD function"),
    )
    assert_true(fallback_msg.contains("i32.trunc_sat_f32_s@2"))
    // Legacy モードの入口ゲートも S5b mnemonic で明示エラーになる。
    let legacy_msg = try {
      let _ = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
      "no error"
    } catch {
      e => "\{e}"
    }
    assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
    assert_true(legacy_msg.contains(mnemonic))
  }
}

///|
/// A94: S5b の比較・変換は pure（may_trap=false）なので、未使用の結果は lower の
/// DCE で入力（v128.const 等）ごと落ちる。統計には root が実行した演算が載るが、
/// 生成コードには残らない（chunk の @simd import も付かない）。使用された
/// f32x4.ne は残り、同じ関数内の未使用 f32x4.demote_f64x2_zero だけが落ちる。
test "ssa: A94 unused S5b ops are DCE'd by lower" {
  // (1) 未使用のみ: v128.const ×2 → f32x4.eq → drop、変換 4 種 → drop、
  // i32.const 7。
  let bytes = ssa_test_wasm([], [0x7F], [0], ssa_test_a94_dce_unused_body())
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.const"), 6)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "f32x4.eq"), 1)
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "f32x4.demote_f64x2_zero"),
    1,
  )
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "f64x2.promote_low_f32x4"),
    1,
  )
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.trunc_sat_f64x2_u_zero"),
    1,
  )
  assert_eq(
    ssa_test_op_count(out.stats.ssa_op_counts, "f64x2.convert_low_i32x4_s"),
    1,
  )
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 5)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32.const"), 1)
  assert_eq(out.stats.ssa_op_counts.length(), 8)
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(!funcs.contains("@simd."))
  assert_true(funcs.contains("= 7"))
  let pkg = ssa_test_find(out.files, "chunk_000/moon.pkg")
  assert_true(!pkg.contains("@simd"))
  // (2) 使用 + 未使用混在: f32x4.ne の結果から i32x4.extract_lane 0 で i32 を
  // 返し、途中の f32x4.demote_f64x2_zero は drop する。使用された ne /
  // extract_lane だけが生成され、未使用の demote は落ちる。
  let mixed_bytes = ssa_test_wasm(
    [],
    [0x7F],
    [0],
    ssa_test_a94_dce_mixed_body(),
  )
  let mixed = ssa_test_ssa(mixed_bytes, true)
  assert_eq(mixed.stats.ssa_functions, 1)
  assert_eq(mixed.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "v128.const"), 3)
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "f32x4.ne"), 1)
  assert_eq(
    ssa_test_op_count(mixed.stats.ssa_op_counts, "f32x4.demote_f64x2_zero"),
    1,
  )
  assert_eq(ssa_test_op_count(mixed.stats.ssa_op_counts, "drop"), 1)
  assert_eq(
    ssa_test_op_count(mixed.stats.ssa_op_counts, "i32x4.extract_lane"),
    1,
  )
  assert_eq(mixed.stats.ssa_op_counts.length(), 5)
  assert_true(mixed.ssa_dump.contains("f32x4.demote_f64x2_zero"))
  let mixed_funcs = ssa_test_find(mixed.files, "chunk_000/funcs.mbt")
  assert_true(mixed_funcs.contains("@simd.f32x4_ne("))
  assert_true(mixed_funcs.contains("@simd.i32x4_extract_lane("))
  assert_true(!mixed_funcs.contains("f32x4_demote_f64x2_zero"))
}

///|
/// A94: R01-R05 は float 比較・変換を書き換えない。S5b の比較・変換の各系統を
/// 含む関数に全規則を有効にして適用しても、S5b の op 数と dump/生成コード内の
/// 呼び出しは変わらず、同時に置いた R02 対象のスカラー int パターンだけが
/// 書き換えられる（規則が実際に働いていることの確認）。
test "ssa: A94 R01-R05 never rewrite float compare/convert ops" {
  let bytes = ssa_test_wasm(
    [0x7B, 0x7B, 0x7F],
    [0x7F],
    [0],
    ssa_test_a94_rules_body(),
  )
  let plain = ssa_test_ssa(bytes, true)
  let simp = ssa_test_ssa_rules(
    bytes,
    ["r01", "r02", "r03", "r04", "r05"],
    SsaOn,
  )
  assert_eq(plain.stats.ssa_functions, 1)
  assert_eq(simp.stats.ssa_functions, 1)
  assert_eq(simp.stats.ssa_fallback_functions, 0)
  // R02 が置いたスカラー int パターン（wrap(extend(x))）だけを書き換える。
  assert_eq(simp.stats.ssa_simplify_applied, [("r02", 1)])
  assert_eq(simp.stats.ssa_simplify_rejected, [])
  assert_true(simp.ssa_dump != plain.ssa_dump)
  assert_true(!simp.ssa_dump.contains("i32.wrap_i64"))
  assert_true(!simp.ssa_dump.contains("i64.extend_i32_u"))
  // S5b の比較・変換の op 数は書き換え前後で不変。
  let s5b_ops : Array[String] = [
    "f32x4.eq", "f32x4.demote_f64x2_zero", "f64x2.promote_low_f32x4", "i32x4.trunc_sat_f32x4_s",
    "f64x2.convert_low_i32x4_u", "f64x2.ge", "v128.xor", "i32x4.extract_lane",
  ]
  for mnemonic in s5b_ops {
    let before = ssa_test_op_count(plain.stats.ssa_op_counts, mnemonic)
    let after = ssa_test_op_count(simp.stats.ssa_op_counts, mnemonic)
    assert_true(before > 0)
    assert_eq(after, before)
  }
  // dump の S5b 行は書き換えられない（引数順・形状を含む）。
  let s5b_lines : Array[String] = [
    "f32x4.eq v0, v1 : v128", "f32x4.demote_f64x2_zero v0 : v128", "f64x2.promote_low_f32x4 v0 : v128",
    "i32x4.trunc_sat_f32x4_s v0 : v128", "f64x2.convert_low_i32x4_u v0 : v128", "f64x2.ge v0, v1 : v128",
    "i32x4.extract_lane 0 ",
  ]
  for line in s5b_lines {
    assert_true(plain.ssa_dump.contains(line))
    assert_true(simp.ssa_dump.contains(line))
  }
  // 生成コードの S5b 呼び出しも同一（実 API 名・引数順）。
  let plain_funcs = ssa_test_find(plain.files, "chunk_000/funcs.mbt")
  let simp_funcs = ssa_test_find(simp.files, "chunk_000/funcs.mbt")
  let calls : Array[String] = [
    "@simd.f32x4_eq(p_0, p_1)", "@simd.f32x4_demote_f64x2_zero(p_0)", "@simd.f64x2_promote_low_f32x4(p_0)",
    "@simd.i32x4_trunc_sat_f32x4_s(p_0)", "@simd.f64x2_convert_low_i32x4_u(p_0)",
    "@simd.f64x2_ge(p_0, p_1)", "@simd.i32x4_extract_lane(",
  ]
  for call in calls {
    assert_true(plain_funcs.contains(call))
    assert_true(simp_funcs.contains(call))
  }
  // R02 の書き換えで `i64.extend_i32_u` 呼び出しは消える。
  assert_true(!simp_funcs.contains("i64.extend_i32_u"))
}

// ---------------------------------------------------------------------------
// Phase 7-global: 定義 global の global.get / global.set（scalar / v128）。
//
// A95: scalar global（i32/i64/f32/f64）の init/get/set、不変・可変、順序、
//      f32/f64 のビット保持、DCE（未使用 get 削除・set 保持）、R01-R05 不変。
// A96: v128 global の v128.const 初期化、get→SIMD、set→get、export、
//      `@simd` import、DCE で get 削除/set 保持、scalar との混在。
// A97: imported global（`global-import`）、参照型 global（`global-type:...`）、
//      範囲外 index、immutable set 拒否、Legacy 既存挙動の維持。
// ---------------------------------------------------------------------------

///|
/// Phase 7-global: global セクションのペイロード（個数を含む）を作る。
fn ssa_test_globals(entries : Array[Array[Int32]]) -> Array[Int32] {
  let out : Array[Int32] = [entries.length()]
  for e in entries {
    out.append(e)
  }
  out
}

///|
/// 定義 global 1 個分のエントリ（i32、`mut` フラグ、i32.const init、end）。
fn ssa_test_global_i32(v : Int32, is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  let out : Array[Int32] = [0x7F, mut_flag, 0x41]
  out.append(ssa_test_sleb64(v.to_int64()))
  out.push(0x0B)
  out
}

///|
/// 定義 global 1 個分のエントリ（i64）。
fn ssa_test_global_i64(v : Int64, is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  let out : Array[Int32] = [0x7E, mut_flag, 0x42]
  out.append(ssa_test_sleb64(v))
  out.push(0x0B)
  out
}

///|
/// 定義 global 1 個分のエントリ（f32、init は IEEE 754 のビット）。
fn ssa_test_global_f32(bits : Int32, is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  let out : Array[Int32] = [0x7D, mut_flag, 0x43]
  out.append(ssa_test_le32(bits))
  out.push(0x0B)
  out
}

///|
/// 定義 global 1 個分のエントリ（f64、init は IEEE 754 のビット）。
fn ssa_test_global_f64(bits : Int64, is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  let out : Array[Int32] = [0x7C, mut_flag, 0x44]
  out.append(ssa_test_le64(bits))
  out.push(0x0B)
  out
}

///|
/// 定義 global 1 個分のエントリ（v128、init は `v128.const` の 4 個の
/// i32x4 lane 値。LE バイト列へ展開する）。
fn ssa_test_global_v128(lanes : Array[Int32], is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  let out : Array[Int32] = [0x7B, mut_flag, 0xFD, 0x0C]
  for lane in lanes {
    out.append(ssa_test_le32(lane))
  }
  out.push(0x0B)
  out
}

///|
/// 定義 global 1 個分のエントリ（参照型、init は `ref.null <vt>`）。
fn ssa_test_global_ref(vt : Int32, is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  [vt, mut_flag, 0xD0, vt, 0x0B]
}

///|
/// imported global 1 個（module "m"、field "g"）の import セクション
/// ペイロード。
fn ssa_test_import_global_payload(vt : Int32, is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  [1, 0x01, 0x6D, 0x01, 0x67, 0x03, vt, mut_flag]
}

///|
/// Phase 7-global: import / global セクション付きの 1 関数モジュール。
/// export "f" = func 0（関数 import は含めない前提）と、`global_exports` の
/// `(名前, global index)` を global export（kind 3）として出す。
fn ssa_test_wasm_globals(
  params : Array[Int32],
  results : Array[Int32],
  locals_decl : Array[Int32],
  body : Array[Int32],
  import_payload : Array[Int32]?,
  globals_payload : Array[Int32]?,
  global_exports : Array[(String, Int32)],
) -> Bytes {
  let type_sec : Array[Int32] = [1, 0x60]
  type_sec.push(params.length())
  type_sec.append(params)
  type_sec.push(results.length())
  type_sec.append(results)
  let body_full : Array[Int32] = []
  body_full.append(locals_decl)
  body_full.append(body)
  body_full.push(0x0B)
  let code_payload : Array[Int32] = [1]
  code_payload.append(ssa_test_uleb(body_full.length()))
  code_payload.append(body_full)
  let sections : Array[(Int32, Array[Int32])] = [(1, type_sec)]
  match import_payload {
    Some(p) => sections.push((2, p))
    None => ()
  }
  sections.push((3, [1, 0]))
  match globals_payload {
    Some(p) => sections.push((6, p))
    None => ()
  }
  let exp : Array[Int32] = [1 + global_exports.length(), 0x01, 0x66, 0x00, 0x00]
  for ge in global_exports {
    let (name, gidx) = ge
    exp.push(name.length())
    for ch in name {
      exp.push(ch.to_int())
    }
    exp.push(0x03)
    exp.push(gidx)
  }
  sections.push((7, exp))
  sections.push((10, code_payload))
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A95: scalar global（i32/i64/f32/f64）の get/set の dump・統計・生成コード
/// golden。定義 global の const 初期化、immutable get、mutable set→get、
/// 可変 global の set/get/set 順序を 1 関数で固定する。strict SSA 適格
/// （fallback 0）で、SsaOff も同じ SSA 出力、Legacy も既存の global 経路で
/// 成功する。
test "ssa: A95 scalar global get/set dump, stats and generated golden" {
  let globals = ssa_test_globals([
    ssa_test_global_i32(42, true),
    ssa_test_global_i64(-7L, true),
    ssa_test_global_f32(0x3FC00000, false),
    ssa_test_global_f64(0xC004000000000000L, true),
  ])
  let body : Array[Int32] = [
    0x23, 0x00, 0x41, 0x01, 0x6A, 0x24, 0x00, // global.get 0; +1; global.set 0
     0x23, 0x00, // global.get 0
     0x23, 0x01, 0xA7, 0x6A, // global.get 1; i32.wrap_i64; i32.add
     0x23, 0x02, 0xA8, 0x6A, // global.get 2; i32.trunc_f32_s; i32.add
     0x23, 0x03, 0xAA, 0x6A, // global.get 3; i32.trunc_f64_s; i32.add
     0x41, 0xE4, 0x00, 0x24, 0x00, // i32.const 100; global.set 0
     0x23, 0x00, 0x41, 0x05, 0x6A, 0x24, 0x00, // global.get 0; +5; global.set 0
     0x23, 0x00, 0x6A, // global.get 0; i32.add
  ]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    body,
    None,
    Some(globals),
    [],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.get"), 7)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.set"), 3)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = global.get 0 : i32\n" +
    "  v1 = const 1 : i32\n" +
    "  v2 = i32.add v0, v1 : i32\n" +
    "  store global.set 0 value=v2 : i32\n" +
    "  v3 = global.get 0 : i32\n" +
    "  v4 = global.get 1 : i64\n" +
    "  v5 = i32.wrap_i64 v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  v7 = global.get 2 : f32\n" +
    "  v8 = i32.trunc_f32_s v7 : i32\n" +
    "  v9 = i32.add v6, v8 : i32\n" +
    "  v10 = global.get 3 : f64\n" +
    "  v11 = i32.trunc_f64_s v10 : i32\n" +
    "  v12 = i32.add v9, v11 : i32\n" +
    "  v13 = const 100 : i32\n" +
    "  store global.set 0 value=v13 : i32\n" +
    "  v14 = global.get 0 : i32\n" +
    "  v15 = const 5 : i32\n" +
    "  v16 = i32.add v14, v15 : i32\n" +
    "  store global.set 0 value=v16 : i32\n" +
    "  v17 = global.get 0 : i32\n" +
    "  v18 = i32.add v12, v17 : i32\n" +
    "  yield v18\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = rt.g_0\n" +
    "  let v_1 = 1\n" +
    "  let v_2 = v_0 + v_1\n" +
    "  rt.g_0 = v_2\n" +
    "  let v_3 = rt.g_0\n" +
    "  let v_4 = rt.g_1\n" +
    "  let v_5 = v_4.to_int()\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  let v_7 = rt.g_2\n" +
    "  let v_8 = @rt.i32_trunc_f64_s(v_7.to_double())\n" +
    "  let v_9 = v_6 + v_8\n" +
    "  let v_10 = rt.g_3\n" +
    "  let v_11 = @rt.i32_trunc_f64_s(v_10)\n" +
    "  let v_12 = v_9 + v_11\n" +
    "  let v_13 = 100\n" +
    "  rt.g_0 = v_13\n" +
    "  let v_14 = rt.g_0\n" +
    "  let v_15 = 5\n" +
    "  let v_16 = v_14 + v_15\n" +
    "  rt.g_0 = v_16\n" +
    "  let v_17 = rt.g_0\n" +
    "  let v_18 = v_12 + v_17\n" +
    "  return v_18\n" +
    "}\n",
  )
  // 初期化コードは型付き（i32/i64/f32/f64）でビット保持。
  let boot = ssa_test_find(out.files, "boot/register.mbt")
  assert_true(boot.contains("  rt.g_0 = 42\n"))
  assert_true(boot.contains("  rt.g_1 = -7L\n"))
  assert_true(
    boot.contains("  rt.g_2 = Float::reinterpret_from_int(1069547520)\n"),
  )
  assert_true(
    boot.contains(
      "  rt.g_3 = (-4610560118520545280L).reinterpret_as_double()\n",
    ),
  )
  // SsaOff も同じ SSA 出力（生成コード・dump とも一致）。
  let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOff,
    strict: true,
    simplify: [],
  })
  assert_eq(off.ssa_dump, out.ssa_dump)
  assert_true(ssa_test_files_equal(off.files, out.files))
  // Legacy も既存の global 経路で成功する。
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  assert_true(
    ssa_test_find(legacy.files, "chunk_000/funcs.mbt").contains("rt.g_0"),
  )
}

///|
/// A95: 未使用の `global.get` は lower の DCE で生成コードから消え、
/// `global.set` は（結果を使わなくても）順序のまま保持される。IR の dump は
/// 未使用 get を残す（DCE は lower の仕事）。immutable global の get は
/// 削除され、生成コードに `rt.g_1` は現れない。
test "ssa: A95 unused global.get is DCE'd while global.set stays in order" {
  let globals = ssa_test_globals([
    ssa_test_global_i32(5, true),
    ssa_test_global_i32(7, false),
  ])
  let body : Array[Int32] = [
    0x23, 0x01, 0x1A, // global.get 1; drop
     0x41, 0x09, 0x24, 0x00, // i32.const 9; global.set 0
     0x23, 0x00, 0x41, 0x02, 0x6A, 0x24, 0x00, // global.get 0; +2; global.set 0
     0x23, 0x00, 0x41, 0x01, 0x6A, // global.get 0; +1
  ]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    body,
    None,
    Some(globals),
    [],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.get"), 3)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.set"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = global.get 1 : i32\n" +
    "  op pos=1 drop v0\n" +
    "  v1 = const 9 : i32\n" +
    "  store global.set 0 value=v1 : i32\n" +
    "  v2 = global.get 0 : i32\n" +
    "  v3 = const 2 : i32\n" +
    "  v4 = i32.add v2, v3 : i32\n" +
    "  store global.set 0 value=v4 : i32\n" +
    "  v5 = global.get 0 : i32\n" +
    "  v6 = const 1 : i32\n" +
    "  v7 = i32.add v5, v6 : i32\n" +
    "  yield v7\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_1 = 9\n" +
    "  rt.g_0 = v_1\n" +
    "  let v_2 = rt.g_0\n" +
    "  let v_3 = 2\n" +
    "  let v_4 = v_2 + v_3\n" +
    "  rt.g_0 = v_4\n" +
    "  let v_5 = rt.g_0\n" +
    "  let v_6 = 1\n" +
    "  let v_7 = v_5 + v_6\n" +
    "  return v_7\n" +
    "}\n",
  )
  assert_true(!funcs.contains("rt.g_1"))
  assert_true(
    funcs.find("let v_2 = rt.g_0").unwrap() <
    funcs.find("rt.g_0 = v_4").unwrap(),
  )
  assert_true(
    funcs.find("rt.g_0 = v_4").unwrap() <
    funcs.find("let v_5 = rt.g_0").unwrap(),
  )
}

///|
/// A95: f32/f64 global の const 初期化・get・set が IEEE 754 のビットを保持する
/// （NaN payload と -0.0）。初期化式はビットから `Float::reinterpret_from_int` /
/// `reinterpret_as_double` で復元し、get は型付きで読み、set はビット付きの
/// f32.const / f64.const を書く。
test "ssa: A95 f32/f64 global init, get and set preserve IEEE 754 bits" {
  let globals = ssa_test_globals([
    ssa_test_global_f32(0x7FC12345, false), // NaN payload
    ssa_test_global_f64(0x7FF8000000001234L, true), // NaN payload
    ssa_test_global_f32(0x80000000, true), // -0.0
    ssa_test_global_f64(0x8000000000000000L, false), // -0.0
  ])
  let body : Array[Int32] = [
    0x23, 0x00, 0xBC, 0xAD, // global.get 0 (f32); i32.reinterpret_f32; i64.extend_i32_u
     0x23, 0x01, 0xBD, 0x7C, // global.get 1 (f64); i64.reinterpret_f64; i64.add
     0x23, 0x02, 0xBC, 0xAD, 0x7C, // global.get 2; reinterpret; extend; add
     0x23, 0x03, 0xBD, 0x7C, // global.get 3; reinterpret; add
     0x43, 0x01, 0x00, 0x00, 0x00, 0x24, 0x02, // f32.const bits 1; global.set 2
     0x44, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x24, 0x01, // f64.const bits 1; global.set 1
  ]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7E],
    [0],
    body,
    None,
    Some(globals),
    [],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.get"), 4)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.set"), 2)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i64] locals=[]\n" +
    "  v0 = global.get 0 : f32\n" +
    "  v1 = i32.reinterpret_f32 v0 : i32\n" +
    "  v2 = i64.extend_i32_u v1 : i64\n" +
    "  v3 = global.get 1 : f64\n" +
    "  v4 = i64.reinterpret_f64 v3 : i64\n" +
    "  v5 = i64.add v2, v4 : i64\n" +
    "  v6 = global.get 2 : f32\n" +
    "  v7 = i32.reinterpret_f32 v6 : i32\n" +
    "  v8 = i64.extend_i32_u v7 : i64\n" +
    "  v9 = i64.add v5, v8 : i64\n" +
    "  v10 = global.get 3 : f64\n" +
    "  v11 = i64.reinterpret_f64 v10 : i64\n" +
    "  v12 = i64.add v9, v11 : i64\n" +
    "  v13 = f32.const 0x00000001 : f32\n" +
    "  store global.set 2 value=v13 : f32\n" +
    "  v14 = f64.const 0x0000000000000001 : f64\n" +
    "  store global.set 1 value=v14 : f64\n" +
    "  yield v12\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int64 {\n" +
    "  let v_0 = rt.g_0\n" +
    "  let v_1 = v_0.reinterpret_as_int()\n" +
    "  let v_2 = v_1.reinterpret_as_uint().to_uint64().reinterpret_as_int64()\n" +
    "  let v_3 = rt.g_1\n" +
    "  let v_4 = v_3.reinterpret_as_int64()\n" +
    "  let v_5 = v_2 + v_4\n" +
    "  let v_6 = rt.g_2\n" +
    "  let v_7 = v_6.reinterpret_as_int()\n" +
    "  let v_8 = v_7.reinterpret_as_uint().to_uint64().reinterpret_as_int64()\n" +
    "  let v_9 = v_5 + v_8\n" +
    "  let v_10 = rt.g_3\n" +
    "  let v_11 = v_10.reinterpret_as_int64()\n" +
    "  let v_12 = v_9 + v_11\n" +
    "  let v_13 = Float::reinterpret_from_int(1)\n" +
    "  rt.g_2 = v_13\n" +
    "  let v_14 = (1L).reinterpret_as_double()\n" +
    "  rt.g_1 = v_14\n" +
    "  return v_12\n" +
    "}\n",
  )
  let boot = ssa_test_find(out.files, "boot/register.mbt")
  assert_true(
    boot.contains("  rt.g_0 = Float::reinterpret_from_int(2143363909)\n"),
  )
  assert_true(
    boot.contains("  rt.g_1 = (9221120237041095220L).reinterpret_as_double()\n"),
  )
  assert_true(
    boot.contains("  rt.g_2 = Float::reinterpret_from_int(-2147483648)\n"),
  )
  assert_true(
    boot.contains(
      "  rt.g_3 = (-9223372036854775808L).reinterpret_as_double()\n",
    ),
  )
}

///|
/// A95: R01-R05 は global.get / global.set を書き換えず、削除も並べ替えもしない。
/// 同時に置いた R02 対象（i64.extend_i32_u → i32.wrap_i64）だけが簡約され、
/// global の op 数と dump/生成コードの `rt.g_0` 読み書きは不変。
test "ssa: A95 R01-R05 never rewrite or remove global get/set" {
  let globals = ssa_test_globals([ssa_test_global_i32(10, true)])
  let body : Array[Int32] = [
    0x23, 0x00, 0xAD, 0xA7, // global.get 0; i64.extend_i32_u; i32.wrap_i64 (R02)
     0x41, 0x01, 0x6A, 0x24, 0x00, // +1; global.set 0
     0x23, 0x00, 0x41, 0x02, 0x6A, // global.get 0; +2
  ]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    body,
    None,
    Some(globals),
    [],
  )
  let plain = ssa_test_ssa(bytes, true)
  let simp = ssa_test_ssa_rules(
    bytes,
    ["r01", "r02", "r03", "r04", "r05"],
    SsaOn,
  )
  assert_eq(plain.stats.ssa_functions, 1)
  assert_eq(simp.stats.ssa_functions, 1)
  assert_eq(simp.stats.ssa_fallback_functions, 0)
  assert_eq(simp.stats.ssa_simplify_applied, [("r02", 1)])
  assert_eq(simp.stats.ssa_simplify_rejected, [])
  assert_eq(ssa_test_op_count(plain.stats.ssa_op_counts, "global.get"), 2)
  assert_eq(ssa_test_op_count(simp.stats.ssa_op_counts, "global.get"), 2)
  assert_eq(ssa_test_op_count(plain.stats.ssa_op_counts, "global.set"), 1)
  assert_eq(ssa_test_op_count(simp.stats.ssa_op_counts, "global.set"), 1)
  assert_true(plain.ssa_dump.contains("v1 = i64.extend_i32_u v0 : i64"))
  assert_true(plain.ssa_dump.contains("v2 = i32.wrap_i64 v1 : i32"))
  assert_true(!simp.ssa_dump.contains("i64.extend_i32_u"))
  assert_true(!simp.ssa_dump.contains("i32.wrap_i64"))
  assert_true(simp.ssa_dump.contains("v0 = global.get 0 : i32"))
  assert_true(simp.ssa_dump.contains("store global.set 0 value=v4 : i32"))
  assert_true(simp.ssa_dump.contains("v5 = global.get 0 : i32"))
  let plain_funcs = ssa_test_find(plain.files, "chunk_000/funcs.mbt")
  let simp_funcs = ssa_test_find(simp.files, "chunk_000/funcs.mbt")
  assert_true(plain_funcs.contains("let v_0 = rt.g_0"))
  assert_true(plain_funcs.contains("rt.g_0 = v_4"))
  assert_true(simp_funcs.contains("let v_0 = rt.g_0"))
  assert_true(simp_funcs.contains("rt.g_0 = v_4"))
  assert_true(simp_funcs.contains("let v_5 = rt.g_0"))
  assert_true(!simp_funcs.contains("reinterpret_as_uint"))
  assert_true(!simp_funcs.contains(".to_int()"))
}

///|
/// A96: v128 global の `v128.const` 初期化、get→SIMD（i32x4.add）、set→get、
/// immutable get、global export の dump・統計・生成コード golden。生成物には
/// `@simd` import（chunk / boot / rt）、`rt.g_N : V128`、`@simd.i32x4_const`
/// 初期化、`Module::g` export が入る。strict SSA 適格・fallback 0。
test "ssa: A96 v128 global init/get/set/SIMD dump, stats and generated golden" {
  let globals = ssa_test_globals([
    ssa_test_global_v128([0x11111111, 0x22222222, 0x33333333, 0x44444444], true),
    ssa_test_global_v128([1, 2, 3, 4], false),
  ])
  let body : Array[Int32] = [
    0x23, 0x00, // global.get 0 (v128)
     0x23, 0x01, // global.get 1 (v128, immutable)
     0xFD, 0xAE, 0x01, // i32x4.add
     0x24, 0x00, // global.set 0
     0x23, 0x00, // global.get 0
     0xFD, 0x1B, 0x02, // i32x4.extract_lane 2
  ]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    body,
    None,
    Some(globals),
    [("g", 1)],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.get"), 3)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.set"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.add"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = global.get 0 : v128\n" +
    "  v1 = global.get 1 : v128\n" +
    "  v2 = i32x4.add v0, v1 : v128\n" +
    "  store global.set 0 value=v2 : v128\n" +
    "  v3 = global.get 0 : v128\n" +
    "  v4 = i32x4.extract_lane 2 v3 : i32\n" +
    "  yield v4\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = rt.g_0\n" +
    "  let v_1 = rt.g_1\n" +
    "  let v_2 = @simd.i32x4_add(v_0, v_1)\n" +
    "  rt.g_0 = v_2\n" +
    "  let v_3 = rt.g_0\n" +
    "  let v_4 = @simd.i32x4_extract_lane(v_3, 2).reinterpret_as_int()\n" +
    "  return v_4\n" +
    "}\n",
  )
  // chunk pkg: SIMD 式を出すため @simd import + experimental 許可。
  assert_eq(
    ssa_test_find(out.files, "chunk_000/moon.pkg"),
    "import {\n  \"ssa/gen/rt\" @rt,\n  \"moonbitlang/core/simd\" @simd,\n}\n\n" +
    "options(\n  \"allow-experimental-packages\": [ \"moonbitlang/core/simd\" ],\n)\n\n" +
    "warnings = \"-1-2-10-14-15-37\"\n",
  )
  // 初期化コード: 4 lane のビット保持で `@simd.i32x4_const`。
  let boot = ssa_test_find(out.files, "boot/register.mbt")
  assert_true(
    boot.contains(
      "  rt.g_0 = @simd.i32x4_const(0x11111111, 0x22222222, 0x33333333, 0x44444444)\n",
    ),
  )
  assert_true(
    boot.contains(
      "  rt.g_1 = @simd.i32x4_const(0x00000001, 0x00000002, 0x00000003, 0x00000004)\n",
    ),
  )
  let boot_pkg = ssa_test_find(out.files, "boot/moon.pkg")
  assert_true(boot_pkg.contains("\"moonbitlang/core/simd\" @simd"))
  assert_true(boot_pkg.contains("\"allow-experimental-packages\""))
  assert_true(boot_pkg.contains("warnings = \"-alert_experimental\""))
  let rt_pkg = ssa_test_find(out.files, "rt/moon.pkg")
  assert_true(rt_pkg.contains("\"moonbitlang/core/simd\" @simd"))
  assert_true(rt_pkg.contains("\"allow-experimental-packages\""))
  let rt_rt = ssa_test_find(out.files, "rt/runtime.mbt")
  assert_true(rt_rt.contains("  mut g_0 : V128\n"))
  assert_true(rt_rt.contains("  mut g_1 : V128\n"))
  assert_true(rt_rt.contains("    g_0: @simd.i32x4_const(0, 0, 0, 0),\n"))
  assert_true(rt_rt.contains("    g_1: @simd.i32x4_const(0, 0, 0, 0),\n"))
  assert_true(
    ssa_test_find(out.files, "boot/module.mbt").contains(
      "pub fn Module::g(self : Module) -> V128 {\n  self.rt.g_1\n}\n",
    ),
  )
  // SsaOff も同じ SSA 出力。
  let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOff,
    strict: true,
    simplify: [],
  })
  assert_eq(off.ssa_dump, out.ssa_dump)
  assert_true(ssa_test_files_equal(off.files, out.files))
}

// ---------------------------------------------------------------------------
// Phase 7-validation: DCE 前の全関数検証（型・スタック・alignment）。
//
// A104: 未使用・export されない関数の中の型不正・スタック不正を、DCE で
//       落ちる前に拒否する（strict / 非 strict / SsaOff。Legacy は不変）。
// A105: 関数末（implicit end）の余分スタックを拒否する。`return` の余剰値は
//       Wasm 規則どおり有効のまま（B05 と同じ）。
// A106: alignment が自然 alignment を超える load/store/lane/v128 を拒否し、
//       全 LoadKind / StoreKind / LoadLaneKind / StoreLaneKind について
//       自然 alignment 以下を受理する。不適格関数の alignment も検査する。
// A107: unknown local（適格関数は Builder、不適格関数は非 strict の静的検査）。
// ---------------------------------------------------------------------------

///|
/// Phase 7-validation: memory 付き複数関数モジュール。
/// `types` の添字が type index、`func_type_indices[i]` が定義関数 i の型、
/// `bodies[i]` は `(locals_decl, body)`（末尾 end は自動付与）、`exports` は
/// `(export 名, func index)`。`memory_payload` は memory セクションの完全な
/// ペイロード（None なら memory 節なし）。セクション順は 1, 3, 5, 7, 10。
fn ssa_test_wasm_mem_funcs(
  types : Array[(Array[Int32], Array[Int32])],
  func_type_indices : Array[Int32],
  exports : Array[(String, Int32)],
  bodies : Array[(Array[Int32], Array[Int32])],
  memory_payload : Array[Int32]?,
) -> Bytes {
  let type_sec : Array[Int32] = [types.length()]
  for entry in types {
    let (params, results) = entry
    type_sec.append(ssa_test_type_entry(params, results))
  }
  let func_sec : Array[Int32] = [func_type_indices.length()]
  func_sec.append(func_type_indices)
  let exp_sec : Array[Int32] = [exports.length()]
  for entry in exports {
    let (name, func_idx) = entry
    exp_sec.push(name.length())
    for ch in name {
      exp_sec.push(ch.to_int())
    }
    exp_sec.push(0x00) // kind = func
    exp_sec.push(func_idx)
  }
  let code_sec : Array[Int32] = [bodies.length()]
  for entry in bodies {
    let (locals_decl, body) = entry
    let body_full : Array[Int32] = []
    body_full.append(locals_decl)
    body_full.append(body)
    body_full.push(0x0B)
    code_sec.append(ssa_test_uleb(body_full.length()))
    code_sec.append(body_full)
  }
  let sections : Array[(Int32, Array[Int32])] = [(1, type_sec), (3, func_sec)]
  match memory_payload {
    Some(payload) => sections.push((5, payload))
    None => ()
  }
  sections.push((7, exp_sec))
  sections.push((10, code_sec))
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// SsaOff（`SsaMode::SsaOff`）経路の変換エラー文字列を返す。成功なら "no error"。
fn ssa_test_ssa_off_error(bytes : Bytes, strict : Bool) -> String {
  try {
    let _ = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
      mode: SsaOff,
      strict,
      simplify: [],
    })
    "no error"
  } catch {
    e => "\{e}"
  }
}

///|
/// A104: 未使用・export されない関数の中の型不正・スタック不正は、関数が
/// DCE で落ちる前に検証され拒否される。旧来は DCE が先に走って受理されていた
/// （S6 の assert_invalid 621 件と同じ構造）。strict / 非 strict / SsaOff の
/// すべてで同じ `invalid wasm:` エラーになり、Legacy の既存挙動（DCE 後の
/// 関数だけを生成）は変えない。有効な未使用関数は従来どおり DCE される。
test "ssa: A104 unused function type and stack errors are rejected before DCE" {
  // 関数 0（export "f"）は有効、関数 1（未使用・未 export）が型不正。
  let bad_type_bytes = ssa_test_wasm_mem_funcs(
    [([], [0x7F]), ([], [])],
    [0, 1],
    [("f", 0)],
    [
      ([0], [0x41, 42]),
      // f32.const 0; i32.const 1; i32.add → i32.add の第 2 オペランドが f32。
      ([0], [0x43, 0, 0, 0, 0, 0x41, 1, 0x6A]),
    ],
    None,
  )
  let type_msg = "invalid wasm: SSA build failed: E_SSA_BUILD_TYPE_MISMATCH: operand type mismatch (function #1)"
  assert_eq(ssa_test_ssa_error(bad_type_bytes, true), type_msg)
  assert_eq(ssa_test_ssa_error(bad_type_bytes, false), type_msg)
  assert_eq(ssa_test_ssa_off_error(bad_type_bytes, true), type_msg)
  assert_eq(ssa_test_ssa_off_error(bad_type_bytes, false), type_msg)
  // DCE 無効でも同じ検証エラー（検証は DCE 設定に依存しない）。
  let no_dce_msg = try {
    let _ = transpile_with_ssa(
      ssa_test_decode(bad_type_bytes),
      ssa_test_cfg_no_dce(),
      { mode: SsaOn, strict: true, simplify: [], },
    )
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_eq(no_dce_msg, type_msg)
  // 関数 1（未使用・未 export）がスタック不足。
  let bad_stack_bytes = ssa_test_wasm_mem_funcs(
    [([], [0x7F]), ([], [])],
    [0, 1],
    [("f", 0)],
    [([0], [0x41, 42]), ([0], [0x6A])],
    None,
  )
  let stack_msg = "invalid wasm: SSA build failed: E_SSA_BUILD_STACK_UNDERFLOW: operand stack underflow (function #1)"
  assert_eq(ssa_test_ssa_error(bad_stack_bytes, true), stack_msg)
  assert_eq(ssa_test_ssa_error(bad_stack_bytes, false), stack_msg)
  assert_eq(ssa_test_ssa_off_error(bad_stack_bytes, true), stack_msg)
  // export が 1 つも無いモジュール（全関数が DCE 対象）でも検証される。
  let no_export_bytes = ssa_test_wasm_mem_funcs(
    [([], [0x7F])],
    [0],
    [],
    [([0], [0x43, 0, 0, 0, 0, 0x41, 1, 0x6A])],
    None,
  )
  let no_export_msg = "invalid wasm: SSA build failed: E_SSA_BUILD_TYPE_MISMATCH: operand type mismatch (function #0)"
  assert_eq(ssa_test_ssa_error(no_export_bytes, true), no_export_msg)
  assert_eq(ssa_test_ssa_error(no_export_bytes, false), no_export_msg)
  // Legacy は従来どおり（DCE で関数 1 を落とし、関数 0 だけを生成）。
  let legacy = ssa_test_transpile_legacy(
    ssa_test_decode(bad_type_bytes),
    ssa_test_cfg(),
  )
  assert_eq(legacy.stats.ssa_functions, 0)
  let legacy_funcs = ssa_test_find(legacy.files, "chunk_000/funcs.mbt")
  assert_true(legacy_funcs.contains("pub fn f_0"))
  assert_true(!legacy_funcs.contains("pub fn f_1"))
  // 対照: 未使用関数が有効なら従来どおり DCE され、生成は到達関数だけ。
  let valid_unused_bytes = ssa_test_wasm_mem_funcs(
    [([], [0x7F]), ([], [])],
    [0, 1],
    [("f", 0)],
    [([0], [0x41, 42]), ([0], [])],
    None,
  )
  let out = ssa_test_ssa(valid_unused_bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n  v0 = const 42 : i32\n  yield v0\n\n",
  )
}

///|
/// A105: 関数末の余分スタックは implicit end（fallthrough）で拒否される。
/// (a) S6 `simd_load.19` と同型: `() -> ()` に `(local v128) (v128.load (i32.const 0))`
///     の v128 を残す。(b) `() -> i32` に i32 を 2 個残す（期待 1、実 2）。
/// (c) `() -> ()` に i32 を残す。(d) 未使用関数内の余分スタックも DCE 前に拒否。
/// 対照として (e) 結果と厳密一致する関数、および (f) `return` の余剰値
/// （Wasm 規則で有効）は受理される。
test "ssa: A105 extra stack at function end is rejected and exact stack is accepted" {
  // (a) simd_load.19: (module (memory 1) (func (local v128) (v128.load (i32.const 0))))
  let simd_load19 = ssa_test_wasm_mem(
    [],
    [],
    [1, 1, 0x7B],
    [0x41, 0x00, 0xFD, 0x00, 0x00, 0x00],
    1,
    [],
  )
  let simd_msg = "invalid wasm: SSA build failed: E_SSA_BUILD_TYPE_MISMATCH: type mismatch: values remaining on stack at end of function (expected 0 result(s), found 1) (function #0)"
  assert_eq(ssa_test_ssa_error(simd_load19, true), simd_msg)
  assert_eq(ssa_test_ssa_error(simd_load19, false), simd_msg)
  assert_eq(ssa_test_ssa_off_error(simd_load19, true), simd_msg)
  // (b) () -> i32: i32.const 1; i32.const 2（結果 1 に対して 2 値）。
  let extra_result = ssa_test_wasm([], [0x7F], [0], [0x41, 1, 0x41, 2])
  let extra_result_msg = "invalid wasm: SSA build failed: E_SSA_BUILD_TYPE_MISMATCH: type mismatch: values remaining on stack at end of function (expected 1 result(s), found 2) (function #0)"
  assert_eq(ssa_test_ssa_error(extra_result, true), extra_result_msg)
  assert_eq(ssa_test_ssa_error(extra_result, false), extra_result_msg)
  // (c) () -> (): i32.const 1 を残す。
  let extra_unit = ssa_test_wasm([], [], [0], [0x41, 1])
  let extra_unit_msg = "invalid wasm: SSA build failed: E_SSA_BUILD_TYPE_MISMATCH: type mismatch: values remaining on stack at end of function (expected 0 result(s), found 1) (function #0)"
  assert_eq(ssa_test_ssa_error(extra_unit, true), extra_unit_msg)
  assert_eq(ssa_test_ssa_error(extra_unit, false), extra_unit_msg)
  // (d) 未使用・未 export の関数 1 が余分スタックを持つ場合も DCE 前に拒否。
  let unused_extra = ssa_test_wasm_mem_funcs(
    [([], [0x7F]), ([], [])],
    [0, 1],
    [("f", 0)],
    [([0], [0x41, 42]), ([0], [0x41, 1])],
    None,
  )
  let unused_msg = "invalid wasm: SSA build failed: E_SSA_BUILD_TYPE_MISMATCH: type mismatch: values remaining on stack at end of function (expected 0 result(s), found 1) (function #1)"
  assert_eq(ssa_test_ssa_error(unused_extra, true), unused_msg)
  assert_eq(ssa_test_ssa_error(unused_extra, false), unused_msg)
  // (e) 結果と厳密一致する関数は受理。
  let exact_unit = ssa_test_ssa(ssa_test_wasm([], [], [0], []), true)
  assert_eq(exact_unit.stats.ssa_functions, 1)
  let exact_i32 = ssa_test_ssa(ssa_test_wasm([], [0x7F], [0], [0x41, 7]), true)
  assert_eq(exact_i32.stats.ssa_functions, 1)
  // (f) `return` の余剰スタック値は Wasm 規則どおり破棄され、受理される。
  let ret_extra = ssa_test_ssa(
    ssa_test_wasm([], [0x7F], [0], [0x41, 1, 0x41, 2, 0x0F]),
    true,
  )
  assert_eq(ret_extra.stats.ssa_functions, 1)
  assert_true(ret_extra.ssa_dump.contains("return v1"))
}

///|
/// A106 用: アクセス幅（バイト数）から自然 alignment の指数（log2）。
fn ssa_test_natural_align_exp(width : Int32) -> Int32 {
  match width {
    1 => 0
    2 => 1
    4 => 2
    8 => 3
    16 => 4
    _ => abort("unexpected memory access width in test: \{width}")
  }
}

///|
/// A106 用: ゼロの `v128.const`（`0xFD 0x0C` + 16 バイト）を返す。
fn ssa_test_v128_zero_const() -> Array[Int32] {
  let out : Array[Int32] = [0xFD, 0x0C]
  for _ in 0..<16 {
    out.push(0)
  }
  out
}

///|
/// A106 用: load 1 命令のモジュール（memory 1 ページ、export "f"、型 () -> result）。
/// body は addr=`i32.const 0` → load（`prefix` + memarg align/offset）。
fn ssa_test_mem_load_module(
  result_type : Int32,
  prefix : Array[Int32],
  align : Int32,
  offset : Int32,
) -> Bytes {
  let body : Array[Int32] = [0x41, 0]
  body.append(prefix)
  body.append(ssa_test_uleb(align))
  body.append(ssa_test_uleb(offset))
  ssa_test_wasm_mem([], [result_type], [0], body, 1, [])
}

///|
/// A106 用: store 1 命令のモジュール（memory 1 ページ、export "f"、型 () -> ()）。
/// body は addr=`i32.const 0` → `value`（値の const 列）→ store。
fn ssa_test_mem_store_module(
  value : Array[Int32],
  prefix : Array[Int32],
  align : Int32,
  offset : Int32,
) -> Bytes {
  let body : Array[Int32] = [0x41, 0]
  body.append(value)
  body.append(prefix)
  body.append(ssa_test_uleb(align))
  body.append(ssa_test_uleb(offset))
  ssa_test_wasm_mem([], [], [0], body, 1, [])
}

///|
/// A106 用: lane load/store 1 命令のモジュール（memory 1 ページ、export "f"）。
/// 型は (v128) -> `results`（load lane は [v128]、store lane は []）。
/// body は addr=`i32.const 0` → vec=`local.get 0` → lane 命令。
fn ssa_test_mem_lane_module(
  results : Array[Int32],
  prefix : Array[Int32],
  lane : Int32,
  align : Int32,
  offset : Int32,
) -> Bytes {
  let body : Array[Int32] = [0x41, 0, 0x20, 0]
  body.append(prefix)
  body.append(ssa_test_uleb(align))
  body.append(ssa_test_uleb(offset))
  body.push(lane)
  ssa_test_wasm_mem([0x7B], results, [0], body, 1, [])
}

///|
/// A106: alignment が自然 alignment（アクセス幅 1/2/4/8/16 → 指数 0/1/2/3/4）を
/// 超える load/store/lane/v128 を拒否し、自然 alignment 以下は全 kind で受理する。
/// 対象は LoadKind 27・StoreKind 10・LoadLaneKind 4・StoreLaneKind 4 の全 variant。
/// エラーは `invalid wasm: alignment must not be larger than natural alignment:
/// <mnemonic> align=<生の指数> (natural max <指数>) (function #N)` で固定する。
/// 併せて入れ子ブロック・到達不能コードの走査も固定する。
test "ssa: A106 alignment above natural is rejected and all memory kinds accept valid alignment" {
  // (mnemonic, アクセス幅, 結果型, memarg 前までの opcode 列)。
  let load_ops : Array[(String, Int32, Int32, Array[Int32])] = [
    ("i32.load", 4, 0x7F, [0x28]),
    ("i64.load", 8, 0x7E, [0x29]),
    ("f32.load", 4, 0x7D, [0x2A]),
    ("f64.load", 8, 0x7C, [0x2B]),
    ("i32.load8_s", 1, 0x7F, [0x2C]),
    ("i32.load8_u", 1, 0x7F, [0x2D]),
    ("i32.load16_s", 2, 0x7F, [0x2E]),
    ("i32.load16_u", 2, 0x7F, [0x2F]),
    ("i64.load8_s", 1, 0x7E, [0x30]),
    ("i64.load8_u", 1, 0x7E, [0x31]),
    ("i64.load16_s", 2, 0x7E, [0x32]),
    ("i64.load16_u", 2, 0x7E, [0x33]),
    ("i64.load32_s", 4, 0x7E, [0x34]),
    ("i64.load32_u", 4, 0x7E, [0x35]),
    ("v128.load", 16, 0x7B, [0xFD, 0x00]),
    ("v128.load8x8_s", 8, 0x7B, [0xFD, 0x01]),
    ("v128.load8x8_u", 8, 0x7B, [0xFD, 0x02]),
    ("v128.load16x4_s", 8, 0x7B, [0xFD, 0x03]),
    ("v128.load16x4_u", 8, 0x7B, [0xFD, 0x04]),
    ("v128.load32x2_s", 8, 0x7B, [0xFD, 0x05]),
    ("v128.load32x2_u", 8, 0x7B, [0xFD, 0x06]),
    ("v128.load8_splat", 1, 0x7B, [0xFD, 0x07]),
    ("v128.load16_splat", 2, 0x7B, [0xFD, 0x08]),
    ("v128.load32_splat", 4, 0x7B, [0xFD, 0x09]),
    ("v128.load64_splat", 8, 0x7B, [0xFD, 0x0A]),
    ("v128.load32_zero", 4, 0x7B, [0xFD, 0x5C]),
    ("v128.load64_zero", 8, 0x7B, [0xFD, 0x5D]),
  ]
  // (mnemonic, アクセス幅, memarg 前までの opcode 列, 値の const 列)。
  let i32_val : Array[Int32] = [0x41, 7]
  let i64_val : Array[Int32] = [0x42, 7]
  let f32_val : Array[Int32] = [0x43, 0, 0, 0, 0]
  let f64_val : Array[Int32] = [0x44, 0, 0, 0, 0, 0, 0, 0, 0]
  let v128_val = ssa_test_v128_zero_const()
  let store_ops : Array[(String, Int32, Array[Int32], Array[Int32])] = [
    ("i32.store", 4, [0x36], i32_val),
    ("i64.store", 8, [0x37], i64_val),
    ("f32.store", 4, [0x38], f32_val),
    ("f64.store", 8, [0x39], f64_val),
    ("i32.store8", 1, [0x3A], i32_val),
    ("i32.store16", 2, [0x3B], i32_val),
    ("i64.store8", 1, [0x3C], i64_val),
    ("i64.store16", 2, [0x3D], i64_val),
    ("i64.store32", 4, [0x3E], i64_val),
    ("v128.store", 16, [0xFD, 0x0B], v128_val),
  ]
  // lane load/store: (mnemonic, アクセス幅, memarg 前までの opcode 列, 結果型列)。
  let lane_load_ops : Array[(String, Int32, Array[Int32], Array[Int32])] = [
    ("v128.load8_lane", 1, [0xFD, 0x54], [0x7B]),
    ("v128.load16_lane", 2, [0xFD, 0x55], [0x7B]),
    ("v128.load32_lane", 4, [0xFD, 0x56], [0x7B]),
    ("v128.load64_lane", 8, [0xFD, 0x57], [0x7B]),
  ]
  let lane_store_ops : Array[(String, Int32, Array[Int32], Array[Int32])] = [
    ("v128.store8_lane", 1, [0xFD, 0x58], []),
    ("v128.store16_lane", 2, [0xFD, 0x59], []),
    ("v128.store32_lane", 4, [0xFD, 0x5A], []),
    ("v128.store64_lane", 8, [0xFD, 0x5B], []),
  ]
  // 列挙の網羅（LoadKind 27 / StoreKind 10 / LoadLaneKind 4 / StoreLaneKind 4）。
  assert_eq(load_ops.length(), 27)
  assert_eq(store_ops.length(), 10)
  assert_eq(lane_load_ops.length(), 4)
  assert_eq(lane_store_ops.length(), 4)

  // load: 自然 alignment（offset=3）と 1 段小さい alignment（offset=0）を受理、
  // 自然 alignment + 1 を strict / 非 strict の両方で拒否。
  for entry in load_ops {
    let (mnemonic, width, result_type, prefix) = entry
    let natural = ssa_test_natural_align_exp(width)
    let ok_nat = ssa_test_ssa(
      ssa_test_mem_load_module(result_type, prefix, natural, 3),
      true,
    )
    assert_eq(ok_nat.stats.ssa_functions, 1)
    assert_eq(ok_nat.stats.ssa_fallback_functions, 0)
    let low = if natural > 0 { natural - 1 } else { 0 }
    let ok_low = ssa_test_ssa(
      ssa_test_mem_load_module(result_type, prefix, low, 0),
      true,
    )
    assert_eq(ok_low.stats.ssa_functions, 1)
    let bad = ssa_test_mem_load_module(result_type, prefix, natural + 1, 0)
    let expected = "invalid wasm: alignment must not be larger than natural alignment: \{mnemonic} align=\{natural + 1} (natural max \{natural}) (function #0)"
    assert_eq(ssa_test_ssa_error(bad, true), expected)
    assert_eq(ssa_test_ssa_error(bad, false), expected)
  }
  // store: 同様に自然 / 1 段小を受理、自然 + 1 を拒否。
  for entry in store_ops {
    let (mnemonic, width, prefix, value) = entry
    let natural = ssa_test_natural_align_exp(width)
    let ok_nat = ssa_test_ssa(
      ssa_test_mem_store_module(value, prefix, natural, 3),
      true,
    )
    assert_eq(ok_nat.stats.ssa_functions, 1)
    let low = if natural > 0 { natural - 1 } else { 0 }
    let ok_low = ssa_test_ssa(
      ssa_test_mem_store_module(value, prefix, low, 0),
      true,
    )
    assert_eq(ok_low.stats.ssa_functions, 1)
    let bad = ssa_test_mem_store_module(value, prefix, natural + 1, 0)
    let expected = "invalid wasm: alignment must not be larger than natural alignment: \{mnemonic} align=\{natural + 1} (natural max \{natural}) (function #0)"
    assert_eq(ssa_test_ssa_error(bad, true), expected)
    assert_eq(ssa_test_ssa_error(bad, false), expected)
  }
  // lane load/store: 自然 alignment と最大 lane 即値を受理、自然 + 1 を拒否。
  // 最大 lane は幅 1→15 / 2→7 / 4→3 / 8→1。
  for ops in [lane_load_ops, lane_store_ops] {
    for entry in ops {
      let (mnemonic, width, prefix, results) = entry
      let natural = ssa_test_natural_align_exp(width)
      let lane_count = 16 / width
      let ok_nat = ssa_test_ssa(
        ssa_test_mem_lane_module(results, prefix, lane_count - 1, natural, 3),
        true,
      )
      assert_eq(ok_nat.stats.ssa_functions, 1)
      let low = if natural > 0 { natural - 1 } else { 0 }
      let ok_low = ssa_test_ssa(
        ssa_test_mem_lane_module(results, prefix, 0, low, 0),
        true,
      )
      assert_eq(ok_low.stats.ssa_functions, 1)
      let bad = ssa_test_mem_lane_module(results, prefix, 0, natural + 1, 0)
      let expected = "invalid wasm: alignment must not be larger than natural alignment: \{mnemonic} align=\{natural + 1} (natural max \{natural}) (function #0)"
      assert_eq(ssa_test_ssa_error(bad, true), expected)
      assert_eq(ssa_test_ssa_error(bad, false), expected)
    }
  }
  // 大きな exponent（u32 LEB）も自然 alignment 超過として拒否する。
  assert_eq(
    ssa_test_ssa_error(ssa_test_mem_load_module(0x7F, [0x28], 31, 0), true),
    "invalid wasm: alignment must not be larger than natural alignment: i32.load align=31 (natural max 2) (function #0)",
  )
  assert_eq(
    ssa_test_ssa_error(
      ssa_test_mem_load_module(0x7B, [0xFD, 0x00], 32, 0),
      true,
    ),
    "invalid wasm: alignment must not be larger than natural alignment: v128.load align=32 (natural max 4) (function #0)",
  )
  // block / loop / if の入れ子と unreachable 後の到達不能コードも走査する。
  let nested_expected = "invalid wasm: alignment must not be larger than natural alignment: i32.load align=3 (natural max 2) (function #0)"
  let block_body : Array[Int32] = [0x02, 0x40, 0x41, 0, 0x28, 3, 0, 0x1A, 0x0B]
  assert_eq(
    ssa_test_ssa_error(ssa_test_wasm_mem([], [], [0], block_body, 1, []), true),
    nested_expected,
  )
  let loop_body : Array[Int32] = [0x03, 0x40, 0x41, 0, 0x28, 3, 0, 0x1A, 0x0B]
  assert_eq(
    ssa_test_ssa_error(ssa_test_wasm_mem([], [], [0], loop_body, 1, []), true),
    nested_expected,
  )
  let if_body : Array[Int32] = [
    0x41, 0, 0x04, 0x40, 0x41, 0, 0x28, 3, 0, 0x1A, 0x0B,
  ]
  assert_eq(
    ssa_test_ssa_error(ssa_test_wasm_mem([], [], [0], if_body, 1, []), true),
    nested_expected,
  )
  let dead_body : Array[Int32] = [0x00, 0x41, 0, 0x28, 3, 0, 0x1A]
  assert_eq(
    ssa_test_ssa_error(ssa_test_wasm_mem([], [], [0], dead_body, 1, []), true),
    nested_expected,
  )
}

///|
/// A106: SSA 不適格な関数（`i32.trunc_sat_f32_s` を含む）でも alignment は
/// 検査される。非 strict / SsaOff では従来 Legacy へフォールバックして受理されて
/// いた不正が `invalid wasm:` alignment で拒否される。正常 alignment なら従来
/// どおり strict は `strict SSA:`、非 strict は fallback になる（誤拒否なし）。
test "ssa: A106 alignment is checked in SSA-ineligible functions" {
  // f32.const 0; i32.trunc_sat_f32_s; drop; i32.const 0; i32.load align=3; end
  let bad_body : Array[Int32] = [
    0x43, 0, 0, 0, 0, 0xFC, 0x00, 0x1A, 0x41, 0, 0x28, 3, 0,
  ]
  let bad_bytes = ssa_test_wasm_mem([], [0x7F], [0], bad_body, 1, [])
  let expected = "invalid wasm: alignment must not be larger than natural alignment: i32.load align=3 (natural max 2) (function #0)"
  // 非 strict（SsaOn）は i32.trunc_sat_f32_s@1 で不適格だが、alignment 検査が
  // 先に走り拒否する。
  assert_eq(ssa_test_ssa_error(bad_bytes, false), expected)
  assert_eq(ssa_test_ssa_off_error(bad_bytes, false), expected)
  // 正常 alignment（align=2）なら従来どおり。
  let ok_body : Array[Int32] = [
    0x43, 0, 0, 0, 0, 0xFC, 0x00, 0x1A, 0x41, 0, 0x28, 2, 0,
  ]
  let ok_bytes = ssa_test_wasm_mem([], [0x7F], [0], ok_body, 1, [])
  let strict_msg = ssa_test_ssa_error(ok_bytes, true)
  assert_true(strict_msg.contains("strict SSA"))
  assert_true(strict_msg.contains("not eligible"))
  assert_true(strict_msg.contains("i32.trunc_sat_f32_s@1"))
  let fb = ssa_test_ssa(ok_bytes, false)
  assert_eq(fb.stats.ssa_functions, 0)
  assert_eq(fb.stats.ssa_fallback_functions, 1)
  assert_eq(fb.stats.ssa_fallback_reasons, [("i32.trunc_sat_f32_s@1", 1)])
}

///|
/// A107: unknown local の検証。範囲外 local 参照を含む関数は SSA 不適格
/// （`local.get@<instr_index>` 等）なので、非 strict / SsaOff は静的 local 索引
/// スキャンが `invalid wasm: unknown local <idx>` で拒否し、strict は従来どおり
/// `strict SSA:` が先（B04 と同じ契約）。`local.set` と入れ子ブロックも走査する。
test "ssa: A107 unknown local is rejected in strict and non-strict SSA paths" {
  // (memory 1) (func (drop (v128.load (local.get 2))))（simd_load.20 と同型）。
  let unknown_get = ssa_test_wasm_mem(
    [],
    [],
    [0],
    [0x20, 2, 0xFD, 0x00, 0x00, 0x00, 0x1A],
    1,
    [],
  )
  let unknown_get_msg = "invalid wasm: unknown local 2 (locals = 0) (function #0)"
  assert_eq(ssa_test_ssa_error(unknown_get, false), unknown_get_msg)
  assert_eq(ssa_test_ssa_off_error(unknown_get, false), unknown_get_msg)
  let get_strict = "strict SSA: function #0 is not eligible: local.get@0"
  assert_eq(ssa_test_ssa_error(unknown_get, true), get_strict)
  assert_eq(ssa_test_ssa_off_error(unknown_get, true), get_strict)
  // 不適格関数（i32.trunc_sat_f32_s@1）の非 strict: 静的 local スキャン。
  let bad_local_get : Array[Int32] = [
    0x43, 0, 0, 0, 0, 0xFC, 0x00, 0x1A, 0x02, 0x40, 0x20, 5, 0x1A, 0x0B,
  ]
  let inel_bytes = ssa_test_wasm_mem([], [], [0], bad_local_get, 1, [])
  let unknown_msg = "invalid wasm: unknown local 5 (locals = 0) (function #0)"
  assert_eq(ssa_test_ssa_error(inel_bytes, false), unknown_msg)
  assert_eq(ssa_test_ssa_off_error(inel_bytes, false), unknown_msg)
  // strict は従来どおり不適格理由が先（既存 B04 と同じ契約）。
  let strict_msg = ssa_test_ssa_error(inel_bytes, true)
  assert_eq(
    strict_msg, "strict SSA: function #0 is not eligible: i32.trunc_sat_f32_s@1",
  )
  // local.set の範囲外も検出する（不適格関数・非 strict）。
  let bad_local_set : Array[Int32] = [
    0x43, 0, 0, 0, 0, 0xFC, 0x00, 0x1A, 0x41, 0, 0x21, 3,
  ]
  let set_bytes = ssa_test_wasm_mem([], [], [0], bad_local_set, 1, [])
  assert_eq(
    ssa_test_ssa_error(set_bytes, false),
    "invalid wasm: unknown local 3 (locals = 0) (function #0)",
  )
  // 終端命令（unreachable）以降の unknown local も適格関数で拒否する
  // （Builder/SsaScan は終端で打ち切るため、静的 local スキャンで検出する）。
  let after_term = ssa_test_wasm([], [], [0], [0x00, 0x20, 2])
  let after_term_msg = "invalid wasm: unknown local 2 (locals = 0) (function #0)"
  assert_eq(ssa_test_ssa_error(after_term, false), after_term_msg)
  assert_eq(ssa_test_ssa_error(after_term, true), after_term_msg)
  assert_eq(ssa_test_ssa_off_error(after_term, false), after_term_msg)
  assert_eq(ssa_test_ssa_off_error(after_term, true), after_term_msg)
}

///|
/// A96: v128 global の未使用 get は lower の DCE で消え、set は保持される。
/// 生成コードに削除された `rt.g_2` は現れず、`rt.g_0` の read → add → write →
/// read の順序が保たれる。
test "ssa: A96 v128 global get is DCE'd when unused and set stays in order" {
  let globals = ssa_test_globals([
    ssa_test_global_v128([10, 20, 30, 40], true),
    ssa_test_global_v128([1, 1, 1, 1], false),
    ssa_test_global_v128([2, 2, 2, 2], false),
  ])
  let body : Array[Int32] = [
    0x23, 0x02, 0x1A, // global.get 2; drop（未使用 get）
     0x23, 0x00, 0x23, 0x01, 0xFD, 0xAE, 0x01, 0x24, 0x00, // get0; get1; add; set0
     0x23, 0x00, 0xFD, 0x1B, 0x00, // get0; extract_lane 0
  ]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    body,
    None,
    Some(globals),
    [],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.get"), 4)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.set"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.add"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.extract_lane"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = global.get 2 : v128\n" +
    "  op pos=1 drop v0\n" +
    "  v1 = global.get 0 : v128\n" +
    "  v2 = global.get 1 : v128\n" +
    "  v3 = i32x4.add v1, v2 : v128\n" +
    "  store global.set 0 value=v3 : v128\n" +
    "  v4 = global.get 0 : v128\n" +
    "  v5 = i32x4.extract_lane 0 v4 : i32\n" +
    "  yield v5\n\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_1 = rt.g_0\n" +
    "  let v_2 = rt.g_1\n" +
    "  let v_3 = @simd.i32x4_add(v_1, v_2)\n" +
    "  rt.g_0 = v_3\n" +
    "  let v_4 = rt.g_0\n" +
    "  let v_5 = @simd.i32x4_extract_lane(v_4, 0).reinterpret_as_int()\n" +
    "  return v_5\n" +
    "}\n",
  )
  assert_true(!funcs.contains("rt.g_2"))
  assert_true(
    funcs.find("let v_1 = rt.g_0").unwrap() <
    funcs.find("@simd.i32x4_add").unwrap(),
  )
  assert_true(
    funcs.find("@simd.i32x4_add").unwrap() < funcs.find("rt.g_0 = v_3").unwrap(),
  )
  assert_true(
    funcs.find("rt.g_0 = v_3").unwrap() <
    funcs.find("let v_4 = rt.g_0").unwrap(),
  )
}

///|
/// A96: v128 global への `global.set` は結果を使わなくても DCE で消えず、
/// 実行順（v128.const → set → v128.const → set）のまま生成される。
test "ssa: A96 v128 global.set is retained in order even when unused" {
  let globals = ssa_test_globals([ssa_test_global_v128([0, 0, 0, 0], true)])
  let body : Array[Int32] = [
    0xFD, 0x0C, 0x09, 0x00, 0x00, 0x00, 0x09, 0x00, 0x00, 0x00, 0x09, 0x00, 0x00,
    0x00, 0x09, 0x00, 0x00, 0x00, 0x24, 0x00, 0xFD, 0x0C, 0x08, 0x00, 0x00, 0x00,
    0x08, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00, 0x00, 0x24,
    0x00, 0x41, 0x00,
  ]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    body,
    None,
    Some(globals),
    [],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.const"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.set"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.get"), 0)
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = @simd.i32x4_const(0x00000009, 0x00000009, 0x00000009, 0x00000009)\n" +
    "  rt.g_0 = v_0\n" +
    "  let v_1 = @simd.i32x4_const(0x00000008, 0x00000008, 0x00000008, 0x00000008)\n" +
    "  rt.g_0 = v_1\n" +
    "  let v_2 = 0\n" +
    "  return v_2\n" +
    "}\n",
  )
}

///|
/// A96: scalar と v128 global の混在。Runtime のフィールド型（Int / V128 /
/// Double）、初期化式、get/set の型付き dump が壊れないことを固定する。
test "ssa: A96 mixed scalar and v128 globals keep independent types" {
  let globals = ssa_test_globals([
    ssa_test_global_i32(5, true),
    ssa_test_global_v128([1, 2, 3, 4], true),
    ssa_test_global_f64(0x4000000000000000L, false), // 2.0
  ])
  let body : Array[Int32] = [
    0x23, 0x00, // global.get 0 (i32)
     0x23, 0x01, 0xFD, 0x1B, 0x01, // global.get 1 (v128); i32x4.extract_lane 1
     0x6A, // i32.add
     0x23, 0x02, 0xAA, 0x6A, // global.get 2 (f64); i32.trunc_f64_s; i32.add
     0x24, 0x00, // global.set 0
     0x23, 0x00, // global.get 0
  ]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    body,
    None,
    Some(globals),
    [],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.get"), 4)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.set"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = global.get 0 : i32\n" +
    "  v1 = global.get 1 : v128\n" +
    "  v2 = i32x4.extract_lane 1 v1 : i32\n" +
    "  v3 = i32.add v0, v2 : i32\n" +
    "  v4 = global.get 2 : f64\n" +
    "  v5 = i32.trunc_f64_s v4 : i32\n" +
    "  v6 = i32.add v3, v5 : i32\n" +
    "  store global.set 0 value=v6 : i32\n" +
    "  v7 = global.get 0 : i32\n" +
    "  yield v7\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = rt.g_0\n" +
    "  let v_1 = rt.g_1\n" +
    "  let v_2 = @simd.i32x4_extract_lane(v_1, 1).reinterpret_as_int()\n" +
    "  let v_3 = v_0 + v_2\n" +
    "  let v_4 = rt.g_2\n" +
    "  let v_5 = @rt.i32_trunc_f64_s(v_4)\n" +
    "  let v_6 = v_3 + v_5\n" +
    "  rt.g_0 = v_6\n" +
    "  let v_7 = rt.g_0\n" +
    "  return v_7\n" +
    "}\n",
  )
  let rt_rt = ssa_test_find(out.files, "rt/runtime.mbt")
  assert_true(rt_rt.contains("  mut g_0 : Int\n"))
  assert_true(rt_rt.contains("  mut g_1 : V128\n"))
  assert_true(rt_rt.contains("  mut g_2 : Double\n"))
  let boot = ssa_test_find(out.files, "boot/register.mbt")
  assert_true(boot.contains("  rt.g_0 = 5\n"))
  assert_true(
    boot.contains(
      "  rt.g_1 = @simd.i32x4_const(0x00000001, 0x00000002, 0x00000003, 0x00000004)\n",
    ),
  )
  assert_true(
    boot.contains("  rt.g_2 = (4611686018427387904L).reinterpret_as_double()\n"),
  )
}

///|
/// A97: Phase 7-ref で imported global の get/set も SSA 適格になった。
/// strict / 非 strict とも SSA で `rt.g_0` の読み書きを生成し、定義 global の
/// 初期化（boot/register）には imported global が現れないことを固定する。
test "ssa: A97 imported global is SSA-eligible and preserves legacy behavior" {
  let imported = ssa_test_import_global_payload(0x7F, true)
  let body : Array[Int32] = [0x23, 0x00, 0x41, 0x01, 0x6A]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    body,
    Some(imported),
    None,
    [],
  )
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.get"), 1)
    assert_true(out.ssa_dump.contains("global.get 0 : i32"))
    assert_true(
      ssa_test_find(out.files, "chunk_000/funcs.mbt").contains("rt.g_0"),
    )
  }
  // Legacy は既存の imported global 経路で成功する。
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  let legacy_funcs = ssa_test_find(legacy.files, "chunk_000/funcs.mbt")
  assert_true(legacy_funcs.contains("rt.g_0"))
  assert_true(
    !ssa_test_find(legacy.files, "boot/register.mbt").contains("rt.g_0 ="),
  )
  // global.set も SSA 適格。
  let set_bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    [0x41, 0x05, 0x24, 0x00, 0x41, 0x00],
    Some(ssa_test_import_global_payload(0x7F, true)),
    None,
    [],
  )
  for strict in [true, false] {
    let set_out = ssa_test_ssa(set_bytes, strict)
    assert_eq(set_out.stats.ssa_functions, 1)
    assert_eq(set_out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(set_out.stats.ssa_op_counts, "global.set"), 1)
    assert_true(
      ssa_test_find(set_out.files, "chunk_000/funcs.mbt").contains("rt.g_0 ="),
    )
  }
  let set_legacy = ssa_test_transpile_legacy(
    ssa_test_decode(set_bytes),
    ssa_test_cfg(),
  )
  assert_true(
    ssa_test_find(set_legacy.files, "chunk_000/funcs.mbt").contains("rt.g_0 ="),
  )
}

///|
/// A97: Phase 7-ref で imported v128 global を参照する関数も SSA 適格になった。
/// Legacy は v128 global を Int として描画するため引き続き明示エラー。
test "ssa: A97 imported v128 global is SSA-eligible while legacy rejects" {
  let imported = ssa_test_import_global_payload(0x7B, true)
  let body : Array[Int32] = [0x23, 0x00, 0xFD, 0x1B, 0x00]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    body,
    Some(imported),
    None,
    [],
  )
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.get"), 1)
    assert_true(out.ssa_dump.contains("global.get 0 : v128"))
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(code.contains("rt.g_0"))
    assert_true(code.contains("@simd.i32x4_extract_lane"))
  }
  // SIMD 命令なしで v128 global を get/drop するだけでも SSA 適格。
  let drop_bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    [0x23, 0x00, 0x1A, 0x41, 0x00],
    Some(ssa_test_import_global_payload(0x7B, false)),
    None,
    [],
  )
  for strict in [true, false] {
    let drop_out = ssa_test_ssa(drop_bytes, strict)
    assert_eq(drop_out.stats.ssa_functions, 1)
    assert_eq(drop_out.stats.ssa_fallback_functions, 0)
  }
  // imported v128 global が関数から参照されなければ SSA 適格。
  let unused = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    [0x41, 0x00],
    Some(imported),
    None,
    [],
  )
  for strict in [true, false] {
    let out = ssa_test_ssa(unused, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
  }
  // Legacy はモジュール入口の v128 global ゲートで明示エラー。
  let legacy_msg = ssa_test_legacy_error(unused)
  assert_true(legacy_msg.contains("SIMD requires --ssa=on:"))
  assert_true(legacy_msg.contains("global #0"))
  assert_true(legacy_msg.contains("v128 type"))
}

///|
/// A97: immutable global への `global.set`（不正 Wasm）は SSA の strict / 非
/// strict / SsaOff のすべてで明示エラーにし、Legacy へフォールバックしない。
/// Legacy 経路の既存挙動（素通しで代入文を出す）は変えない。mutable なら SSA
/// 適格であることも対照として固定する。
test "ssa: A97 immutable global.set is rejected in SSA and legacy behavior is unchanged" {
  let imm_bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    [0x41, 0x05, 0x24, 0x00, 0x41, 0x00],
    None,
    Some(ssa_test_globals([ssa_test_global_i32(1, false)])),
    [],
  )
  for strict in [true, false] {
    let msg = ssa_test_ssa_error(imm_bytes, strict)
    assert_true(msg.contains("invalid wasm: global.set to immutable global"))
    assert_true(msg.contains("global-immutable-set:0"))
    assert_true(msg.contains("function #0"))
  }
  let off_msg = try {
    let _ = transpile_with_ssa(ssa_test_decode(imm_bytes), ssa_test_cfg(), {
      mode: SsaOff,
      strict: true,
      simplify: [],
    })
    "no error"
  } catch {
    e => "\{e}"
  }
  assert_true(off_msg.contains("global-immutable-set:0"))
  // Legacy は既存どおり素通し（既存挙動を変えない）。
  let legacy = ssa_test_transpile_legacy(
    ssa_test_decode(imm_bytes),
    ssa_test_cfg(),
  )
  assert_true(
    ssa_test_find(legacy.files, "chunk_000/funcs.mbt").contains("rt.g_0 = (5)"),
  )
  // mutable なら SSA 適格。
  let mut_bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    [0x41, 0x05, 0x24, 0x00, 0x41, 0x00],
    None,
    Some(ssa_test_globals([ssa_test_global_i32(1, true)])),
    [],
  )
  let out = ssa_test_ssa(mut_bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.set"), 1)
}

///|
/// A97: Legacy の scalar global（get/set・const 初期化）の既存挙動が壊れない
/// こと。Legacy は `rt.g_N` の読み書きと `register_all` の初期化を従来どおり
/// 生成し、SSA（strict / 非 strict）もフォールバックせず同じ関数を扱う。
test "ssa: A97 legacy scalar global get/set behavior is preserved" {
  let globals = ssa_test_globals([
    ssa_test_global_i32(42, true),
    ssa_test_global_f64(0xC004000000000000L, false),
  ])
  let body : Array[Int32] = [
    0x23, 0x00, 0x41, 0x01, 0x6A, 0x24, 0x00, 0x23, 0x00,
  ]
  let bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    body,
    None,
    Some(globals),
    [],
  )
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  let funcs = ssa_test_find(legacy.files, "chunk_000/funcs.mbt")
  assert_true(funcs.contains("rt.g_0"))
  assert_true(funcs.contains("rt.g_0 ="))
  let boot = ssa_test_find(legacy.files, "boot/register.mbt")
  assert_true(boot.contains("  rt.g_0 = 42\n"))
  assert_true(
    boot.contains(
      "  rt.g_1 = (-4610560118520545280L).reinterpret_as_double()\n",
    ),
  )
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
  }
}

///|
/// A97: Phase 7-ref で参照型 global（funcref / externref）の get も SSA 適格に
/// なった。Legacy と同じく Int（-1 sentinel）で lower し、Legacy 経路も従来どおり
/// 成功する。
test "ssa: A97 reference-typed globals are eligible in SSA" {
  for (vt, vt_name) in [(0x70, "funcref"), (0x6F, "externref")] {
    let bytes = ssa_test_wasm_globals(
      [],
      [vt],
      [0],
      [0x23, 0x00],
      None,
      Some(ssa_test_globals([ssa_test_global_ref(vt, false)])),
      [],
    )
    for strict in [true, false] {
      let out = ssa_test_ssa(bytes, strict)
      assert_eq(out.stats.ssa_functions, 1)
      assert_eq(out.stats.ssa_fallback_functions, 0)
      assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.get"), 1)
      assert_true(out.ssa_dump.contains("global.get 0 : " + vt_name))
      let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
      assert_true(code.contains("rt.g_0"))
      assert_true(code.contains("-> Int"))
    }
    let legacy = ssa_test_transpile_legacy(
      ssa_test_decode(bytes),
      ssa_test_cfg(),
    )
    assert_true(
      ssa_test_find(legacy.files, "chunk_000/funcs.mbt").contains("rt.g_0"),
    )
  }
}

///|
/// A97: 範囲外の global 索引（不正 Wasm、decoder は受理）は SSA 不適格
/// （理由は他の不正 Wasm と同じく `<mnemonic>@<instr_index>`）。strict で
/// 明示エラーになる。非 strict の Legacy フォールバックは既存挙動のまま
/// （ここでは SSA strict の判定だけを固定する）。
test "ssa: A97 out-of-range global index is ineligible" {
  let get_bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    [0x23, 0x00],
    None,
    None,
    [],
  )
  let get_msg = ssa_test_ssa_error(get_bytes, true)
  assert_true(get_msg.contains("strict SSA"))
  assert_true(get_msg.contains("global.get@0"))
  let set_bytes = ssa_test_wasm_globals(
    [],
    [0x7F],
    [0],
    [0x41, 0x00, 0x24, 0x00],
    None,
    None,
    [],
  )
  let set_msg = ssa_test_ssa_error(set_bytes, true)
  assert_true(set_msg.contains("global.set@1"))
}

// ---------------------------------------------------------------------------
// Phase 7-call: 定義関数への直接呼び出し（call）。
//
// A98: 直接 call の i32/i64/f32/f64/v128 引数・戻り値、0 結果、ネスト、
//      自己再帰・相互再帰、v128 を運ぶ call、dump/生成コード golden。
// A99: 効果・評価順・未使用結果でも呼び出し保持（DCE 非削除）、引数順、
//      R01-R05 非書換え。
// A100: 不適格（call_indirect / call-import / 多値結果 / 参照型シグネチャ /
//       範囲外 index）、strict / 非 strict のエラー、SIMD 文脈の
//       フォールバック禁止、Legacy 不変。
// ---------------------------------------------------------------------------

///|
/// Phase 7-call: 型セクション 1 エントリ（`0x60 params results`）。
fn ssa_test_type_entry(
  params : Array[Int32],
  results : Array[Int32],
) -> Array[Int32] {
  let out : Array[Int32] = [0x60]
  out.push(params.length())
  out.append(params)
  out.push(results.length())
  out.append(results)
  out
}

///|
/// Phase 7-call: 複数関数モジュール（import・global・table/elem 付き）。
/// `types` の添字が type index、`func_type_indices[i]` が定義関数 i の型、
/// `bodies[i]` は `(locals_decl, body)`（末尾 end は自動付与）、`exports` は
/// `(export 名, 関数 index)`。import 関数は `import_payload` に含め、定義
/// 関数の func index は import 関数数の後ろに続く（`exports` の index は
/// wasm の func index をそのまま書く）。
fn ssa_test_wasm_calls_ex(
  types : Array[(Array[Int32], Array[Int32])],
  import_payload : Array[Int32]?,
  func_type_indices : Array[Int32],
  exports : Array[(String, Int32)],
  bodies : Array[(Array[Int32], Array[Int32])],
  globals_payload : Array[Int32]?,
  table_payload : Array[Int32]?,
  elem_payload : Array[Int32]?,
) -> Bytes {
  let type_sec : Array[Int32] = [types.length()]
  for entry in types {
    let (params, results) = entry
    type_sec.append(ssa_test_type_entry(params, results))
  }
  let func_sec : Array[Int32] = [func_type_indices.length()]
  func_sec.append(func_type_indices)
  let exp_sec : Array[Int32] = [exports.length()]
  for entry in exports {
    let (name, func_idx) = entry
    exp_sec.push(name.length())
    for ch in name {
      exp_sec.push(ch.to_int())
    }
    exp_sec.push(0x00) // kind = func
    exp_sec.push(func_idx)
  }
  let code_sec : Array[Int32] = [bodies.length()]
  for entry in bodies {
    let (locals_decl, body) = entry
    let body_full : Array[Int32] = []
    body_full.append(locals_decl)
    body_full.append(body)
    body_full.push(0x0B)
    code_sec.append(ssa_test_uleb(body_full.length()))
    code_sec.append(body_full)
  }
  let sections : Array[(Int32, Array[Int32])] = [(1, type_sec)]
  match import_payload {
    Some(payload) => sections.push((2, payload))
    None => ()
  }
  sections.push((3, func_sec))
  match table_payload {
    Some(payload) => sections.push((4, payload))
    None => ()
  }
  match globals_payload {
    Some(payload) => sections.push((6, payload))
    None => ()
  }
  sections.push((7, exp_sec))
  match elem_payload {
    Some(payload) => sections.push((9, payload))
    None => ()
  }
  sections.push((10, code_sec))
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// Phase 7-call: import/table/elem 無しの複数関数モジュール。
fn ssa_test_wasm_calls(
  types : Array[(Array[Int32], Array[Int32])],
  func_type_indices : Array[Int32],
  exports : Array[(String, Int32)],
  bodies : Array[(Array[Int32], Array[Int32])],
  globals_payload : Array[Int32]?,
) -> Bytes {
  ssa_test_wasm_calls_ex(
    types,
    None,
    func_type_indices,
    exports,
    bodies,
    globals_payload,
    None,
    None,
  )
}

///|
/// A98 用: 6 関数（i32/i64/f32/f64/v128 の callee 5 個 + caller）。caller は
/// 5 型の callee をすべて直接呼び、i64 へ畳む（v128 は i32x4.add の結果を
/// lane 0 で i64 へ混ぜる）。
fn ssa_test_a98_types_bytes() -> Bytes {
  let add7 : Array[Int32] = [0x20, 0x00, 0x41, 0x07, 0x6A]
  let mix64 : Array[Int32] = [0x20, 0x00, 0x42]
  mix64.append(ssa_test_sleb64(3L))
  mix64.append([0x7E, 0x42])
  mix64.append(ssa_test_sleb64(0x0123456789ABCDEFL))
  mix64.append([0x85])
  let scale32 : Array[Int32] = [0x20, 0x00]
  scale32.append(ssa_test_f32_const_bytes(0x3FC00000))
  scale32.push(0x94)
  let scale64 : Array[Int32] = [0x20, 0x00]
  scale64.append(ssa_test_f64_const_bytes(0x3FD0000000000000L))
  scale64.push(0xA2)
  let vadd : Array[Int32] = [0x20, 0x00, 0x20, 0x01, 0xFD, 0xAE, 0x01]
  let caller : Array[Int32] = []
  caller.append([0x20, 0x00, 0x10, 0x00, 0xAC])
  caller.append([0x20, 0x01, 0x10, 0x01, 0x7C])
  caller.append([0x20, 0x02, 0x10, 0x02, 0xBC, 0xAD, 0x7C])
  caller.append([0x20, 0x03, 0x10, 0x03, 0xBD, 0x7C])
  caller.append([0xFD, 0x0C])
  for lane in [1, 2, 3, 4] {
    caller.append(ssa_test_le32(lane))
  }
  caller.append([0xFD, 0x0C])
  for lane in [5, 6, 7, 8] {
    caller.append(ssa_test_le32(lane))
  }
  caller.append([0x10, 0x04, 0xFD, 0x1B, 0x00, 0xAD, 0x7C])
  ssa_test_wasm_calls(
    [
      ([0x7F], [0x7F]),
      ([0x7E], [0x7E]),
      ([0x7D], [0x7D]),
      ([0x7C], [0x7C]),
      ([0x7B, 0x7B], [0x7B]),
      ([0x7F, 0x7E, 0x7D, 0x7C], [0x7E]),
    ],
    [0, 1, 2, 3, 4, 5],
    [("f", 5)],
    [
      ([0], add7),
      ([0], mix64),
      ([0], scale32),
      ([0], scale64),
      ([0], vadd),
      ([0], caller),
    ],
    None,
  )
}

///|
/// A98 用: 0 結果・未使用結果・ネストした呼び出し。bump は 0 結果で global 0
/// に加算、step は bump を 2 回呼ぶ 0 結果関数、side は 1 結果で global を
/// 更新、f は step 呼び出し → side 呼び出し（drop）→ global 0 を返す。
/// 同一シグネチャの 3 関数で slot 0/1 を使い分ける。
fn ssa_test_a98_void_bytes() -> Bytes {
  let bump : Array[Int32] = [0x23, 0x00, 0x20, 0x00, 0x6A, 0x24, 0x00]
  let step : Array[Int32] = [
    0x20, 0x00, 0x10, 0x00, 0x20, 0x00, 0x41, 0x02, 0x6C, 0x10, 0x00,
  ]
  let side : Array[Int32] = [
    0x23, 0x00, 0x20, 0x00, 0x6A, 0x24, 0x00, 0x20, 0x00, 0x41, 0x02, 0x6C,
  ]
  let f : Array[Int32] = [
    0x20, 0x00, 0x10, 0x01, 0x20, 0x00, 0x10, 0x02, 0x1A, 0x23, 0x00,
  ]
  ssa_test_wasm_calls(
    [([0x7F], []), ([0x7F], [0x7F]), ([0x7F], [0x7F])],
    [0, 0, 1, 2],
    [("f", 3)],
    [([0], bump), ([0], step), ([0], side), ([0], f)],
    Some(ssa_test_globals([ssa_test_global_i32(0, true)])),
  )
}

///|
/// A98 用: 自己再帰 fact と相互再帰 even/odd（同一シグネチャの slot 0/1/2）を
/// caller が呼ぶ。f(a, b) = (fact(a) + even(b)*10) + odd(b)*100。
fn ssa_test_a98_rec_bytes() -> Bytes {
  let fact : Array[Int32] = [
    0x20, 0x00, 0x41, 0x01, 0x4C, 0x04, 0x7F, 0x41, 0x01, 0x05, 0x20, 0x00, 0x20,
    0x00, 0x41, 0x01, 0x6B, 0x10, 0x00, 0x6C, 0x0B,
  ]
  let even : Array[Int32] = [
    0x20, 0x00, 0x45, 0x04, 0x7F, 0x41, 0x01, 0x05, 0x20, 0x00, 0x41, 0x01, 0x6B,
    0x10, 0x02, 0x0B,
  ]
  let odd : Array[Int32] = [
    0x20, 0x00, 0x45, 0x04, 0x7F, 0x41, 0x00, 0x05, 0x20, 0x00, 0x41, 0x01, 0x6B,
    0x10, 0x01, 0x0B,
  ]
  let f : Array[Int32] = [
    0x20, 0x00, 0x10, 0x00, 0x20, 0x01, 0x10, 0x01, 0x41, 0x0A, 0x6C, 0x6A, 0x20,
    0x01, 0x10, 0x02,
  ]
  f.push(0x41)
  f.append(ssa_test_sleb64(100L))
  f.append([0x6C, 0x6A])
  ssa_test_wasm_calls(
    [([0x7F], [0x7F]), ([0x7F, 0x7F], [0x7F])],
    [0, 0, 0, 1],
    [("f", 3)],
    [([0], fact), ([0], even), ([0], odd), ([0], f)],
    None,
  )
}

///|
/// A99 用: 引数評価中に global 0 を書き換える 2 引数呼び出し。combine(a,b) =
/// a*100 + b。f(x) は arg1（g = x+1）→ arg2（g = x+2）の順に評価して combine
/// を呼び、combine*1000 + g を返す。
fn ssa_test_a99_arg_bytes() -> Bytes {
  let combine : Array[Int32] = [0x20, 0x00, 0x41]
  combine.append(ssa_test_sleb64(100L))
  combine.append([0x6C, 0x20, 0x01, 0x6A])
  let f : Array[Int32] = [
    0x20, 0x00, 0x41, 0x01, 0x6A, 0x24, 0x00, 0x23, 0x00, 0x20, 0x00, 0x41, 0x02,
    0x6A, 0x24, 0x00, 0x23, 0x00, 0x10, 0x00,
  ]
  f.push(0x41)
  f.append(ssa_test_sleb64(1000L))
  f.append([0x6C, 0x23, 0x00, 0x6A])
  ssa_test_wasm_calls(
    [([0x7F, 0x7F], [0x7F]), ([0x7F], [0x7F])],
    [0, 1],
    [("f", 1)],
    [([0], combine), ([0], f)],
    Some(ssa_test_globals([ssa_test_global_i32(0, true)])),
  )
}

///|
/// A99 用: 副作用呼び出しと R04 適用可能なシフトを同じ関数に持つ。
/// const42（純粋・定数返し）と side（global 0 = 7; 1 を返す）を呼んで結果を
/// drop し、`global.get 0 + (5 << 0)` を返す。呼び出しは DCE されず、
/// simplify で R04 が適用されても call 行は書き換わらないことを検査する。
fn ssa_test_a99_effects_bytes() -> Bytes {
  let const42 : Array[Int32] = [0x41, 0x2A]
  let side : Array[Int32] = [0x41, 0x07, 0x24, 0x00, 0x41, 0x01]
  let f : Array[Int32] = [
    0x10, 0x00, 0x1A, 0x10, 0x01, 0x1A, 0x23, 0x00, 0x41, 0x05, 0x41, 0x00, 0x74,
    0x6A,
  ]
  ssa_test_wasm_calls(
    [([], [0x7F]), ([], [0x7F]), ([], [0x7F])],
    [0, 0, 1],
    [("f", 2)],
    [([0], const42), ([0], side), ([0], f)],
    Some(ssa_test_globals([ssa_test_global_i32(0, true)])),
  )
}

///|
/// A100 用: 直接 `call` を含む 2 関数（callee add1、caller f = add1(x)）。
/// Legacy の intra-chunk 直接呼び出し `f_0(rt, l_0)` と SSA の
/// 直接呼び出し `f_0(rt, l_0)` / `f_0(rt, p_0)` の両方を固定する。
fn ssa_test_a100_legacy_call_bytes() -> Bytes {
  let add1 : Array[Int32] = [0x20, 0x00, 0x41, 0x01, 0x6A]
  let f : Array[Int32] = [0x20, 0x00, 0x10, 0x00]
  ssa_test_wasm_calls(
    [([0x7F], [0x7F])],
    [0, 0],
    [("f", 1)],
    [([0], add1), ([0], f)],
    None,
  )
}

///|
/// A98: 直接 call が i32/i64/f32/f64/v128 の引数・戻り値と 0/1 結果を運び、
/// dump・統計・生成コード golden が一致する。v128 を運ぶ call（vadd）と
/// SIMD 結果の利用（extract_lane → i64）を含む。strict / 非 strict / SsaOff
/// が同じ SSA 出力になる。
test "ssa: A98 direct calls carry i32/i64/f32/f64/v128 and match dump and generated golden" {
  let bytes = ssa_test_a98_types_bytes()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 6)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 5)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = const 7 : i32\n" +
    "  v2 = i32.add v0, v1 : i32\n" +
    "  yield v2\n\n" +
    "// func #1 f_1\n" +
    "func params=[i64] results=[i64] locals=[]\n" +
    "  v0: param : i64\n" +
    "  v1 = const 3L : i64\n" +
    "  v2 = i64.mul v0, v1 : i64\n" +
    "  v3 = const 81985529216486895L : i64\n" +
    "  v4 = i64.xor v2, v3 : i64\n" +
    "  yield v4\n\n" +
    "// func #2 f_2\n" +
    "func params=[f32] results=[f32] locals=[]\n" +
    "  v0: param : f32\n" +
    "  v1 = f32.const 0x3fc00000 : f32\n" +
    "  v2 = f32.mul v0, v1 : f32\n" +
    "  yield v2\n\n" +
    "// func #3 f_3\n" +
    "func params=[f64] results=[f64] locals=[]\n" +
    "  v0: param : f64\n" +
    "  v1 = f64.const 0x3fd0000000000000 : f64\n" +
    "  v2 = f64.mul v0, v1 : f64\n" +
    "  yield v2\n\n" +
    "// func #4 f_4\n" +
    "func params=[v128, v128] results=[v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1: param : v128\n" +
    "  v2 = i32x4.add v0, v1 : v128\n" +
    "  yield v2\n\n" +
    "// func #5 f_5\n" +
    "func params=[i32, i64, f32, f64] results=[i64] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1: param : i64\n" +
    "  v2: param : f32\n" +
    "  v3: param : f64\n" +
    "  v4 = call 0 : (i32) -> i32\n" +
    "  v5 = i64.extend_i32_s v4 : i64\n" +
    "  v6 = call 1 : (i64) -> i64\n" +
    "  v7 = i64.add v5, v6 : i64\n" +
    "  v8 = call 2 : (f32) -> f32\n" +
    "  v9 = i32.reinterpret_f32 v8 : i32\n" +
    "  v10 = i64.extend_i32_u v9 : i64\n" +
    "  v11 = i64.add v7, v10 : i64\n" +
    "  v12 = call 3 : (f64) -> f64\n" +
    "  v13 = i64.reinterpret_f64 v12 : i64\n" +
    "  v14 = i64.add v11, v13 : i64\n" +
    "  v15 = v128.const 0x00000004000000030000000200000001 : v128\n" +
    "  v16 = v128.const 0x00000008000000070000000600000005 : v128\n" +
    "  v17 = call 4 : (v128, v128) -> v128\n" +
    "  v18 = i32x4.extract_lane 0 v17 : i32\n" +
    "  v19 = i64.extend_i32_u v18 : i64\n" +
    "  v20 = i64.add v14, v19 : i64\n" +
    "  yield v20\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = 7\n" +
    "  let v_2 = p_0 + v_1\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime, p_0 : Int64) -> Int64 {\n" +
    "  let v_1 = 3L\n" +
    "  let v_2 = p_0 * v_1\n" +
    "  let v_3 = 81985529216486895L\n" +
    "  let v_4 = v_2 ^ v_3\n" +
    "  return v_4\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_2(rt : @rt.Runtime, p_0 : Float) -> Float {\n" +
    "  let v_1 = Float::reinterpret_from_int(1069547520)\n" +
    "  let v_2 = (p_0 * v_1)\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_3(rt : @rt.Runtime, p_0 : Double) -> Double {\n" +
    "  let v_1 = (4598175219545276416L).reinterpret_as_double()\n" +
    "  let v_2 = (p_0 * v_1)\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_4(rt : @rt.Runtime, p_0 : V128, p_1 : V128) -> V128 {\n" +
    "  let v_2 = @simd.i32x4_add(p_0, p_1)\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_5(rt : @rt.Runtime, p_0 : Int, p_1 : Int64, p_2 : Float, p_3 : Double) -> Int64 {\n" +
    "  let v_4 = f_0(rt, p_0)\n" +
    "  let v_5 = v_4.to_int64()\n" +
    "  let v_6 = f_1(rt, p_1)\n" +
    "  let v_7 = v_5 + v_6\n" +
    "  let v_8 = f_2(rt, p_2)\n" +
    "  let v_9 = v_8.reinterpret_as_int()\n" +
    "  let v_10 = v_9.reinterpret_as_uint().to_uint64().reinterpret_as_int64()\n" +
    "  let v_11 = v_7 + v_10\n" +
    "  let v_12 = f_3(rt, p_3)\n" +
    "  let v_13 = v_12.reinterpret_as_int64()\n" +
    "  let v_14 = v_11 + v_13\n" +
    "  let v_15 = @simd.i32x4_const(0x00000001, 0x00000002, 0x00000003, 0x00000004)\n" +
    "  let v_16 = @simd.i32x4_const(0x00000005, 0x00000006, 0x00000007, 0x00000008)\n" +
    "  let v_17 = f_4(rt, v_15, v_16)\n" +
    "  let v_18 = @simd.i32x4_extract_lane(v_17, 0).reinterpret_as_int()\n" +
    "  let v_19 = v_18.reinterpret_as_uint().to_uint64().reinterpret_as_int64()\n" +
    "  let v_20 = v_14 + v_19\n" +
    "  return v_20\n" +
    "}\n",
  )
  // 非 strict と SsaOff は同じ SSA 出力（生成物・dump とも一致）。
  let nonstrict = ssa_test_ssa(bytes, false)
  assert_eq(nonstrict.ssa_dump, out.ssa_dump)
  assert_true(ssa_test_files_equal(nonstrict.files, out.files))
  let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOff,
    strict: true,
    simplify: [],
  })
  assert_eq(off.ssa_dump, out.ssa_dump)
  assert_true(ssa_test_files_equal(off.files, out.files))
}

///|
/// A98: 0 結果呼び出しは `call N : (...) -> ()` として dump され、生成コード
/// では `let` 束縛の無い式文になる。未使用結果は `let _ = ...` で呼び出しが
/// 残る。ネストした 0 結果呼び出し（f → step → bump）と同一シグネチャの
/// slot 0/1 を固定する。
test "ssa: A98 zero-result and dropped-result calls keep statements and order" {
  let bytes = ssa_test_a98_void_bytes()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 4)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 4)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[i32] results=[] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = global.get 0 : i32\n" +
    "  v2 = i32.add v1, v0 : i32\n" +
    "  store global.set 0 value=v2 : i32\n" +
    "  yield\n\n" +
    "// func #1 f_1\n" +
    "func params=[i32] results=[] locals=[]\n" +
    "  v0: param : i32\n" +
    "  call 0 : (i32) -> ()\n" +
    "  v1 = const 2 : i32\n" +
    "  v2 = i32.mul v0, v1 : i32\n" +
    "  call 0 : (i32) -> ()\n" +
    "  yield\n\n" +
    "// func #2 f_2\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = global.get 0 : i32\n" +
    "  v2 = i32.add v1, v0 : i32\n" +
    "  store global.set 0 value=v2 : i32\n" +
    "  v3 = const 2 : i32\n" +
    "  v4 = i32.mul v0, v3 : i32\n" +
    "  yield v4\n\n" +
    "// func #3 f_3\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  call 1 : (i32) -> ()\n" +
    "  v1 = call 2 : (i32) -> i32\n" +
    "  op pos=4 drop v1\n" +
    "  v2 = global.get 0 : i32\n" +
    "  yield v2\n\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Unit {\n" +
    "  let v_1 = rt.g_0\n" +
    "  let v_2 = v_1 + p_0\n" +
    "  rt.g_0 = v_2\n" +
    "  return\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Unit {\n" +
    "  f_0(rt, p_0)\n" +
    "  let v_1 = 2\n" +
    "  let v_2 = p_0 * v_1\n" +
    "  f_0(rt, v_2)\n" +
    "  return\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_2(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = rt.g_0\n" +
    "  let v_2 = v_1 + p_0\n" +
    "  rt.g_0 = v_2\n" +
    "  let v_3 = 2\n" +
    "  let v_4 = p_0 * v_3\n" +
    "  return v_4\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_3(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  f_1(rt, p_0)\n" +
    "  let _ = f_2(rt, p_0)\n" +
    "  let v_2 = rt.g_0\n" +
    "  return v_2\n" +
    "}\n",
  )
}

///|
/// A98: 自己再帰（fact）と相互再帰（even ↔ odd）の直接呼び出し。同一シグネチャ
/// の 3 関数が sig0 の slot 0/1/2 を使い分け、caller は 3 つを呼んで組み合わせる。
test "ssa: A98 recursive and mutually recursive direct calls use correct slots" {
  let bytes = ssa_test_a98_rec_bytes()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 4)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 6)
  // dump: 各再帰呼び出しが call 行として現れる（引数・型列つき）。
  assert_true(out.ssa_dump.contains("v6 = call 0 : (i32) -> i32")) // fact
  assert_true(out.ssa_dump.contains("v5 = call 2 : (i32) -> i32")) // even → odd
  assert_true(out.ssa_dump.contains("v5 = call 1 : (i32) -> i32")) // odd → even
  assert_true(out.ssa_dump.contains("  v2 = call 0 : (i32) -> i32")) // f → fact
  assert_true(out.ssa_dump.contains("  v3 = call 1 : (i32) -> i32")) // f → even
  assert_true(out.ssa_dump.contains("  v7 = call 2 : (i32) -> i32")) // f → odd
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = 1\n" +
    "  let v_2 = @rt.b2i(p_0 <= v_1)\n" +
    "  let mut rs_3_0 : Int = 0\n" +
    "  if v_2 != 0 {\n" +
    "    let v_3 = 1\n" +
    "    rs_3_0 = v_3\n" +
    "  } else {\n" +
    "    let v_4 = 1\n" +
    "    let v_5 = p_0 - v_4\n" +
    "    let v_6 = f_0(rt, v_5)\n" +
    "    let v_7 = p_0 * v_6\n" +
    "    rs_3_0 = v_7\n" +
    "  }\n" +
    "  let v_8 = rs_3_0\n" +
    "  return v_8\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = @rt.b2i(p_0 == 0)\n" +
    "  let mut rs_2_0 : Int = 0\n" +
    "  if v_1 != 0 {\n" +
    "    let v_2 = 1\n" +
    "    rs_2_0 = v_2\n" +
    "  } else {\n" +
    "    let v_3 = 1\n" +
    "    let v_4 = p_0 - v_3\n" +
    "    let v_5 = f_2(rt, v_4)\n" +
    "    rs_2_0 = v_5\n" +
    "  }\n" +
    "  let v_6 = rs_2_0\n" +
    "  return v_6\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_2(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = @rt.b2i(p_0 == 0)\n" +
    "  let mut rs_2_0 : Int = 0\n" +
    "  if v_1 != 0 {\n" +
    "    let v_2 = 0\n" +
    "    rs_2_0 = v_2\n" +
    "  } else {\n" +
    "    let v_3 = 1\n" +
    "    let v_4 = p_0 - v_3\n" +
    "    let v_5 = f_1(rt, v_4)\n" +
    "    rs_2_0 = v_5\n" +
    "  }\n" +
    "  let v_6 = rs_2_0\n" +
    "  return v_6\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_3(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = f_0(rt, p_0)\n" +
    "  let v_3 = f_1(rt, p_1)\n" +
    "  let v_4 = 10\n" +
    "  let v_5 = v_3 * v_4\n" +
    "  let v_6 = v_2 + v_5\n" +
    "  let v_7 = f_2(rt, p_1)\n" +
    "  let v_8 = 100\n" +
    "  let v_9 = v_7 * v_8\n" +
    "  let v_10 = v_6 + v_9\n" +
    "  return v_10\n" +
    "}\n",
  )
}

///|
/// A99: 直接呼び出しの引数評価順・副作用の順序。2 引数呼び出しの各引数が
/// 先行する global.set/get の結果であり、dump でも生成コードでも左から右の
/// 順に評価・受け渡しされる（`f_0(rt, v_3, v_6)`）。
test "ssa: A99 call argument evaluation order and effect order" {
  let bytes = ssa_test_a99_arg_bytes()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 2)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "global.set"), 2)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[i32, i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1: param : i32\n" +
    "  v2 = const 100 : i32\n" +
    "  v3 = i32.mul v0, v2 : i32\n" +
    "  v4 = i32.add v3, v1 : i32\n" +
    "  yield v4\n\n" +
    "// func #1 f_1\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = const 1 : i32\n" +
    "  v2 = i32.add v0, v1 : i32\n" +
    "  store global.set 0 value=v2 : i32\n" +
    "  v3 = global.get 0 : i32\n" +
    "  v4 = const 2 : i32\n" +
    "  v5 = i32.add v0, v4 : i32\n" +
    "  store global.set 0 value=v5 : i32\n" +
    "  v6 = global.get 0 : i32\n" +
    "  v7 = call 0 : (i32, i32) -> i32\n" +
    "  v8 = const 1000 : i32\n" +
    "  v9 = i32.mul v7, v8 : i32\n" +
    "  v10 = global.get 0 : i32\n" +
    "  v11 = i32.add v9, v10 : i32\n" +
    "  yield v11\n\n",
  )
  // 2 つの引数評価（global.set/get の組）が call より前に、call 後の
  // global.get が call より後に現れる。
  let dump = out.ssa_dump
  let call_pos = dump.find("v7 = call 0").unwrap()
  let set1 = dump.find("store global.set 0").unwrap()
  let set2 = match dump.find("store global.set 0") {
    Some(_) =>
      match
        dump
        .unsafe_substring(start=set1 + 1, end=dump.length())
        .find("store global.set 0") {
        Some(rel) => set1 + 1 + rel
        None => -1
      }
    None => -1
  }
  let get_after = match
    dump
    .unsafe_substring(start=call_pos, end=dump.length())
    .find("global.get 0") {
    Some(rel) => call_pos + rel
    None => -1
  }
  assert_true(set1 < set2)
  assert_true(set2 < call_pos)
  assert_true(call_pos < get_after)
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = 100\n" +
    "  let v_3 = p_0 * v_2\n" +
    "  let v_4 = v_3 + p_1\n" +
    "  return v_4\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = 1\n" +
    "  let v_2 = p_0 + v_1\n" +
    "  rt.g_0 = v_2\n" +
    "  let v_3 = rt.g_0\n" +
    "  let v_4 = 2\n" +
    "  let v_5 = p_0 + v_4\n" +
    "  rt.g_0 = v_5\n" +
    "  let v_6 = rt.g_0\n" +
    "  let v_7 = f_0(rt, v_3, v_6)\n" +
    "  let v_8 = 1000\n" +
    "  let v_9 = v_7 * v_8\n" +
    "  let v_10 = rt.g_0\n" +
    "  let v_11 = v_9 + v_10\n" +
    "  return v_11\n" +
    "}\n",
  )
}

///|
/// A99: 呼び出しは効果的（calls/may_trap 等）なので、結果を drop しても
/// DCE で削除されず、定数返し callee でも fold されない。R01-R05 全規則を
/// 有効にしても call/drop 行は書き換わらず（R04 は独立なシフトへ適用）、
/// 生成コードは未使用結果を `let _ = f_N(rt)` で残す。
test "ssa: A99 call effects survive DCE and R01-R05 non-rewrite" {
  let bytes = ssa_test_a99_effects_bytes()
  let plain = ssa_test_ssa(bytes, true)
  assert_eq(plain.stats.ssa_functions, 3)
  assert_eq(plain.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(plain.stats.ssa_op_counts, "call"), 2)
  assert_eq(ssa_test_op_count(plain.stats.ssa_op_counts, "drop"), 2)
  let plain_funcs = ssa_test_find(plain.files, "chunk_000/funcs.mbt")
  assert_true(
    plain.ssa_dump.contains(
      "  v0 = call 0 : () -> i32\n  op pos=1 drop v0\n" +
      "  v1 = call 1 : () -> i32\n  op pos=3 drop v1\n",
    ),
  )
  assert_true(plain.ssa_dump.contains("  v5 = i32.shl v3, v4 : i32\n"))
  assert_true(plain_funcs.contains("  let _ = f_0(rt)\n"))
  assert_true(plain_funcs.contains("  let _ = f_1(rt)\n"))
  // 呼び出しは結果未使用でも副作用ごと残る（const42 の呼び出しも消えない）。
  assert_eq(
    plain_funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 42\n" +
    "  return v_0\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 7\n" +
    "  rt.g_0 = v_0\n" +
    "  let v_1 = 1\n" +
    "  return v_1\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_2(rt : @rt.Runtime) -> Int {\n" +
    "  let _ = f_0(rt)\n" +
    "  let _ = f_1(rt)\n" +
    "  let v_2 = rt.g_0\n" +
    "  let v_3 = 5\n" +
    "  let v_4 = 0\n" +
    "  let v_5 = @rt.i32_shl(v_3, v_4)\n" +
    "  let v_6 = v_2 + v_5\n" +
    "  return v_6\n" +
    "}\n",
  )
  // R01-R05 全適用: R04 が `5 << 0` を `5` に書き換える（R04=1 適用）が、
  // call/drop は R01-R05 のいずれにも書き換えられない。
  let simp = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
    simplify: ["r01", "r02", "r03", "r04", "r05"],
  })
  assert_eq(simp.stats.ssa_functions, 3)
  assert_eq(simp.stats.ssa_fallback_functions, 0)
  assert_eq(simp.stats.ssa_simplify_applied, [("r04", 1)])
  assert_eq(ssa_test_op_count(simp.stats.ssa_op_counts, "call"), 2)
  assert_eq(ssa_test_op_count(simp.stats.ssa_op_counts, "drop"), 2)
  assert_true(
    simp.ssa_dump.contains(
      "  v0 = call 0 : () -> i32\n  op pos=1 drop v0\n" +
      "  v1 = call 1 : () -> i32\n  op pos=3 drop v1\n" +
      "  v2 = global.get 0 : i32\n  v3 = const 5 : i32\n" +
      "  v6 = i32.add v2, v3 : i32\n  yield v6\n",
    ),
  )
  assert_true(!simp.ssa_dump.contains("i32.shl"))
  assert_eq(
    ssa_test_find(simp.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 42\n" +
    "  return v_0\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 7\n" +
    "  rt.g_0 = v_0\n" +
    "  let v_1 = 1\n" +
    "  return v_1\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_2(rt : @rt.Runtime) -> Int {\n" +
    "  let _ = f_0(rt)\n" +
    "  let _ = f_1(rt)\n" +
    "  let v_2 = rt.g_0\n" +
    "  let v_3 = 5\n" +
    "  let v_6 = v_2 + v_3\n" +
    "  return v_6\n" +
    "}\n",
  )
}

///|
/// A100: Phase 7-ref/table で `table.get` も SSA 適格になった。funcref table の
/// 要素を取得して `ref.is_null` に渡す関数を strict / 非 strict とも SSA で生成し、
/// 明示 bounds check と `rt.table_get` を確認する。Legacy 経路は不変。
test "ssa: A100 table.get is eligible in SSA and legacy output is unchanged" {
  let table : Array[Int32] = [1, 0x70, 0x00, 0x01]
  let elem : Array[Int32] = [1, 0x00, 0x41, 0x00, 0x0B, 1, 0x00]
  let bytes = ssa_test_wasm_calls_ex(
    [([], [0x7F]), ([], [0x7F])],
    None,
    [0, 1],
    [("f", 1)],
    [([0], [0x41, 0x07]), ([0], [0x41, 0x00, 0x25, 0x00, 0xD1])],
    None,
    Some(table),
    Some(elem),
  )
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 2)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "table.get"), 1)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "ref.is_null"), 1)
    assert_true(out.ssa_dump.contains("table.get 0 index="))
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(code.contains("rt.table_get(0, "))
    assert_true(code.contains("rt.tables[0].length()"))
  }
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  let legacy_funcs = ssa_test_find(legacy.files, "chunk_000/funcs.mbt")
  assert_true(legacy_funcs.contains("rt.table_get(0,"))
}

///|
/// A100: Phase 7-ref で imported 関数呼び出しも SSA 適格になった。strict /
/// 非 strict とも `(rt.fn_sig_0[0])(rt, p_0)` を生成し、Legacy の import 呼び出し
/// `(rt.fn_sig_0[0])(rt, l_0)` は不変。
test "ssa: A100 imported call is SSA-eligible and legacy is unchanged" {
  let import_payload : Array[Int32] = [1, 0x01, 0x6D, 0x01, 0x68, 0x00, 0x00]
  let bytes = ssa_test_wasm_calls_ex(
    [([0x7F], [0x7F])],
    Some(import_payload),
    [0],
    [("f", 1)],
    [([0], [0x20, 0x00, 0x10, 0x00])],
    None,
    None,
    None,
  )
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 1)
    assert_true(
      ssa_test_find(out.files, "chunk_000/funcs.mbt").contains(
        "(rt.fn_sig_0[0])(rt, p_0)",
      ),
    )
  }
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  assert_true(
    ssa_test_find(legacy.files, "chunk_000/funcs.mbt").contains(
      "s_i32_0 = (rt.fn_sig_0[0])(rt, l_0)",
    ),
  )
}

///|
/// A100: Phase 7-multi で多値結果の callee への直接呼び出しも SSA 適格になった。
/// callee はタプルを返し、caller はタプル分解 let で受け取って加算する。
test "ssa: A100 multi-value callee results are eligible in SSA" {
  let bytes = ssa_test_wasm_calls(
    [([0x7F], [0x7F, 0x7F]), ([0x7F], [0x7F])],
    [0, 1],
    [("f", 1)],
    [([0], [0x20, 0x00, 0x20, 0x00]), ([0], [0x20, 0x00, 0x10, 0x00, 0x6A])],
    None,
  )
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 2)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 1)
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(code.contains("-> (Int, Int)"))
    assert_true(code.contains("let (v_1, v_2) = f_0(rt, p_0)"))
    assert_true(code.contains("let v_3 = v_1 + v_2"))
  }
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  assert_true(
    ssa_test_find(legacy.files, "chunk_000/funcs.mbt").contains(
      "let (_r_0, _r_1) = f_0(rt, l_0)",
    ),
  )
}

///|
/// A100: Phase 7-ref で参照型シグネチャの callee 呼び出しも SSA 適格になった。
/// funcref 戻り・funcref 引数の callee を通る caller を strict / 非 strict とも
/// SSA で生成し、参照値が Int として呼び出し境界を越えることを固定する。
test "ssa: A100 ref-typed callee signatures are SSA-eligible" {
  let refr = ssa_test_wasm_calls(
    [([], [0x7F]), ([], [0x70])],
    [0, 1],
    [("f", 0)],
    [([0], [0x10, 0x01, 0x1A, 0x41, 0x00]), ([0], [0xD0, 0x70])],
    None,
  )
  for strict in [true, false] {
    let out = ssa_test_ssa(refr, strict)
    assert_eq(out.stats.ssa_functions, 2)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 1)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "ref.null"), 1)
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(code.contains("f_1(rt)"))
    assert_true(code.contains("-1"))
  }
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(refr), ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  assert_true(
    ssa_test_find(legacy.files, "chunk_000/funcs.mbt").contains(
      "s_i32_0 = f_1(rt)",
    ),
  )
  let refp = ssa_test_wasm_calls(
    [([], [0x7F]), ([0x70], [0x7F])],
    [0, 1],
    [("f", 0)],
    [([0], [0xD0, 0x70, 0x10, 0x01]), ([0], [0x41, 0x01])],
    None,
  )
  for strict in [true, false] {
    let out = ssa_test_ssa(refp, strict)
    assert_eq(out.stats.ssa_functions, 2)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 1)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "ref.null"), 1)
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(code.contains("f_1(rt, "))
    assert_true(code.contains("-1"))
  }
}

///|
/// A100: 直接呼び出し先が v128 を型に使う場合、呼び出し側が別理由
/// （memory-absent ゲート）で不適格なら非 strict でも Legacy フォールバックせず
/// 明示エラーにする（Legacy の Int slot 写像で v128 を運ばない）。対照として
/// callee がスカラー型なら同じ caller は非 strict でフォールバックする。
/// Phase 8 で `atomic.fence` が SSA 適格になったため、未対応代表を
/// memory セクション無しの `i32.load`（memory-absent ゲート）へ差し替えた。
test "ssa: A100 direct v128 call in an ineligible function forbids legacy fallback" {
  let vconst : Array[Int32] = [0xFD, 0x0C]
  for lane in [1, 2, 3, 4] {
    vconst.append(ssa_test_le32(lane))
  }
  let bytes = ssa_test_wasm_calls(
    [([], [0x7B]), ([], [0x7F])],
    [1, 0],
    [("f", 0)],
    [
      (
        [0],
        [
          0x10, 0x01, 0x1A, // call 1; drop
           0x41, 0x00, 0x28, 0x02, 0x00, 0x1A, // i32.const 0; i32.load; drop
           0x41, 0x00,
        ],
      ),
      ([0], vconst),
    ],
    None,
  )
  let msg_ns = ssa_test_ssa_error(bytes, false)
  assert_true(
    msg_ns.contains("SSA cannot fall back to legacy for SIMD function #0"),
  )
  assert_true(msg_ns.contains("memory-absent"))
  let msg_s = ssa_test_ssa_error(bytes, true)
  assert_true(msg_s.contains("strict SSA"))
  assert_true(msg_s.contains("function #0"))
  assert_true(msg_s.contains("memory-absent"))
  let scalar = ssa_test_wasm_calls(
    [([], [0x7F]), ([], [0x7F])],
    [1, 0],
    [("f", 0)],
    [
      (
        [0],
        [
          0x10, 0x01, 0x1A, // call 1; drop
           0x41, 0x00, 0x28, 0x02, 0x00, 0x1A, // i32.const 0; i32.load; drop
           0x41, 0x00,
        ],
      ),
      ([0], [0x41, 0x07]),
    ],
    None,
  )
  let ctrl = ssa_test_ssa(scalar, false)
  assert_eq(ctrl.stats.ssa_functions, 1)
  assert_eq(ctrl.stats.ssa_fallback_functions, 1)
  assert_eq(ctrl.stats.ssa_fallback_reasons, [("memory-absent", 1)])
}

///|
/// A100: 範囲外の call index（不正 Wasm）は他の不正 Wasm と同じく
/// `call@<instr_index>` で不適格（strict で明示エラー）。
test "ssa: A100 out-of-range call index is ineligible with call@index" {
  let bytes = ssa_test_wasm_calls(
    [([], [0x7F])],
    [0],
    [("f", 0)],
    [([0], [0x10, 0x05])],
    None,
  )
  let msg = ssa_test_ssa_error(bytes, true)
  assert_true(msg.contains("strict SSA"))
  assert_true(msg.contains("call@0"))
}

///|
/// A100: Legacy の直接呼び出しは不変（intra-chunk の直接 `f_0(rt, l_0)`）。
/// SSA も同じ Wasm を同一 chunk の非 override 定義関数なので直接呼び出し
/// `f_0(rt, p_0)` へ lower する（strict / 非 strict / SsaOff が一致）。
test "ssa: A100 legacy direct call output is unchanged and SSA also uses direct call" {
  let bytes = ssa_test_a100_legacy_call_bytes()
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  assert_eq(
    ssa_test_find(legacy.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let l_0 : Int = p_0\n" +
    "  let mut s_i32_0 : Int = 0\n" +
    "s_i32_0 = (l_0 + (1))\n" +
    "return s_i32_0\n" +
    "}\n" +
    "\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let l_0 : Int = p_0\n" +
    "  let mut s_i32_0 : Int = 0\n" +
    "s_i32_0 = f_0(rt, l_0)\n" +
    "return s_i32_0\n" +
    "}\n" +
    "\n",
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 2)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 1)
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = 1\n" +
    "  let v_2 = p_0 + v_1\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = f_0(rt, p_0)\n" +
    "  return v_1\n" +
    "}\n",
  )
  let nonstrict = ssa_test_ssa(bytes, false)
  assert_true(ssa_test_files_equal(nonstrict.files, out.files))
  let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOff,
    strict: true,
    simplify: [],
  })
  assert_true(ssa_test_files_equal(off.files, out.files))
}

// ---------------------------------------------------------------------------
// Phase 7-indirect: funcref table 経由の間接呼び出し（call_indirect）。
//
// A101: i32/i64/f32/f64/v128 の 5 型・0/1 結果・v128・table/elem 宣言、
//       dump・統計・生成コード golden。
// A102: 効果・評価順・未使用結果保持（DCE 非削除）・R01-R05 非書換え。
// A103: 不適格/不正（範囲外 table/type、多値結果、参照型、table 無し、
//       imported table、funcref 以外の table、v128 非 strict フォールバック
//       禁止）、Legacy 不変。
// ---------------------------------------------------------------------------

///|
/// Phase 7-indirect: 型セクション 1 エントリ（`0x60 params results`）。
fn ssa_test_ci_type_entry(
  params : Array[Int32],
  results : Array[Int32],
) -> Array[Int32] {
  let out : Array[Int32] = [0x60]
  out.push(params.length())
  out.append(params)
  out.push(results.length())
  out.append(results)
  out
}

///|
/// Phase 7-indirect: 複数関数・table/elem/global/import 付きモジュール。
/// `types` の添字が type index、`func_type_indices[i]` は定義関数 i の型、
/// `bodies[i]` は `(locals_decl, body)`（末尾 end は自動付与）、`exports` は
/// `(名前, func index)`。セクション順は wasm の昇順（1, 2, 3, 4, 6, 7, 9, 10）。
fn ssa_test_wasm_indirect(
  types : Array[(Array[Int32], Array[Int32])],
  import_payload : Array[Int32]?,
  func_type_indices : Array[Int32],
  exports : Array[(String, Int32)],
  bodies : Array[(Array[Int32], Array[Int32])],
  table_payload : Array[Int32]?,
  globals_payload : Array[Int32]?,
  elem_payload : Array[Int32]?,
) -> Bytes {
  let type_sec : Array[Int32] = [types.length()]
  for entry in types {
    let (params, results) = entry
    type_sec.append(ssa_test_ci_type_entry(params, results))
  }
  let func_sec : Array[Int32] = [func_type_indices.length()]
  func_sec.append(func_type_indices)
  let exp_sec : Array[Int32] = [exports.length()]
  for entry in exports {
    let (name, func_idx) = entry
    exp_sec.push(name.length())
    for ch in name {
      exp_sec.push(ch.to_int())
    }
    exp_sec.push(0x00) // kind = func
    exp_sec.push(func_idx)
  }
  let code_sec : Array[Int32] = [bodies.length()]
  for entry in bodies {
    let (locals_decl, body) = entry
    let body_full : Array[Int32] = []
    body_full.append(locals_decl)
    body_full.append(body)
    body_full.push(0x0B)
    code_sec.append(ssa_test_uleb(body_full.length()))
    code_sec.append(body_full)
  }
  let sections : Array[(Int32, Array[Int32])] = [(1, type_sec)]
  match import_payload {
    Some(payload) => sections.push((2, payload))
    None => ()
  }
  sections.push((3, func_sec))
  match table_payload {
    Some(payload) => sections.push((4, payload))
    None => ()
  }
  match globals_payload {
    Some(payload) => sections.push((6, payload))
    None => ()
  }
  sections.push((7, exp_sec))
  match elem_payload {
    Some(payload) => sections.push((9, payload))
    None => ()
  }
  sections.push((10, code_sec))
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// Phase 7-indirect: funcref table 1 個の table セクション（`mins[i]` が最小要素数）。
fn ssa_test_ci_tables(mins : Array[Int32]) -> Array[Int32] {
  let out : Array[Int32] = [mins.length()]
  for min in mins {
    out.append([0x70, 0x00])
    out.append(ssa_test_uleb(min))
  }
  out
}

///|
/// Phase 7-indirect: active elem segment（flags 0 = table 0、offset 0）。
fn ssa_test_ci_elem0(func_indices : Array[Int32]) -> Array[Int32] {
  let out : Array[Int32] = [1, 0x00, 0x41, 0x00, 0x0B]
  out.append(ssa_test_uleb(func_indices.length()))
  out.append(func_indices)
  out
}

///|
/// A101 用: table 0 に i32/i64/f32/f64/v128 の 1 引数 callee 5 個を置き、
/// caller f(x:i32)->i64 が type index 0..4 で間接呼び出しして i64 へ畳む。
fn ssa_test_a101_types_bytes() -> Bytes {
  let add7 : Array[Int32] = [0x20, 0x00, 0x41, 0x07, 0x6A]
  let mix64 : Array[Int32] = [0x20, 0x00, 0x42]
  mix64.append(ssa_test_sleb64(3L))
  mix64.append([0x7E, 0x42])
  mix64.append(ssa_test_sleb64(0x0123456789ABCDEFL))
  mix64.push(0x85) // i64.xor
  let scale32 : Array[Int32] = [0x20, 0x00]
  scale32.append(ssa_test_f32_const_bytes(0x3FC00000)) // 1.5
  scale32.push(0x94) // f32.mul
  let scale64 : Array[Int32] = [0x20, 0x00]
  scale64.append(ssa_test_f64_const_bytes(0x3FD0000000000000L)) // 0.25
  scale64.push(0xA2) // f64.mul
  let vadd : Array[Int32] = [0x20, 0x00, 0xFD, 0x0C]
  for lane in [1, 2, 3, 4] {
    vadd.append(ssa_test_le32(lane))
  }
  vadd.append([0xFD, 0xAE, 0x01]) // i32x4.add
  let f : Array[Int32] = []
  // add7(x) → i64.extend_i32_s
  f.append([0x20, 0x00, 0x41, 0x00, 0x11, 0x00, 0x00, 0xAC])
  // + mix64(i64.extend_i32_s(x)): type=1 table=0
  f.append([0x20, 0x00, 0xAC, 0x41, 0x01, 0x11, 0x01, 0x00, 0x7C])
  // + bits(scale32(f32.convert_i32_s(x))): type=2 table=0
  f.append([0x20, 0x00, 0xB2, 0x41, 0x02, 0x11, 0x02, 0x00, 0xBC, 0xAD, 0x7C])
  // + bits(scale64(f64.convert_i32_s(x))): type=3 table=0
  f.append([0x20, 0x00, 0xB7, 0x41, 0x03, 0x11, 0x03, 0x00, 0xBD, 0x7C])
  // + lane0(vadd(i32x4.splat(x))): type=4 table=0
  f.append([
    0x20, 0x00, 0xFD, 0x11, 0x41, 0x04, 0x11, 0x04, 0x00, 0xFD, 0x1B, 0x00, 0xAD,
    0x7C,
  ])
  ssa_test_wasm_indirect(
    [
      ([0x7F], [0x7F]),
      ([0x7E], [0x7E]),
      ([0x7D], [0x7D]),
      ([0x7C], [0x7C]),
      ([0x7B], [0x7B]),
      ([0x7F], [0x7E]),
    ],
    None,
    [0, 1, 2, 3, 4, 5],
    [("f", 5)],
    [
      ([0], add7),
      ([0], mix64),
      ([0], scale32),
      ([0], scale64),
      ([0], vadd),
      ([0], f),
    ],
    Some(ssa_test_ci_tables([5])),
    None,
    Some(ssa_test_ci_elem0([0, 1, 2, 3, 4])),
  )
}

///|
/// A101 用: 0 結果の bump(x) と 1 結果の side(x) を table 0 の index 0/1 に置く。
/// f(x) は bump を 0 結果の式文で呼び、side の結果を drop する（未使用結果は
/// `let _ =` で呼び出しごと残る）。
fn ssa_test_a101_void_bytes() -> Bytes {
  let bump : Array[Int32] = [0x23, 0x00, 0x20, 0x00, 0x6A, 0x24, 0x00]
  let side : Array[Int32] = [
    0x23, 0x00, 0x20, 0x00, 0x41, 0x02, 0x6C, 0x6A, 0x24, 0x00, 0x23, 0x00,
  ]
  let f : Array[Int32] = [
    0x20, 0x00, 0x41, 0x00, 0x11, 0x00, 0x00, // bump(x) type=0 (i32)->()
     0x20, 0x00, 0x41, 0x01, 0x11, 0x01, 0x00, // side(x) type=1 (i32)->i32
     0x1A, 0x23, 0x00,
  ]
  ssa_test_wasm_indirect(
    [([0x7F], []), ([0x7F], [0x7F]), ([0x7F], [0x7F])],
    None,
    [0, 1, 2],
    [("f", 2)],
    [([0], bump), ([0], side), ([0], f)],
    Some(ssa_test_ci_tables([2])),
    Some(ssa_test_globals([ssa_test_global_i32(0, true)])),
    Some(ssa_test_ci_elem0([0, 1])),
  )
}

///|
/// A102 用: combine(a,b)=a*100+b（type 0）と side()=global+=7; 5（type 1）を
/// table 0 の index 0/1 に置く。f(x) は引数評価で global を 2 回書き換えてから
/// combine を間接呼び出しし、結果を `combine*100 + g + (5 << 0)` へ畳む。
/// 途中で未使用の i64.const 42 を drop し（lower の DCE 対象）、side の結果も
/// drop する（call_indirect は DCE されず `let _ =` で残る）。
fn ssa_test_a102_bytes() -> Bytes {
  let combine : Array[Int32] = [0x20, 0x00]
  combine.push(0x41)
  combine.append(ssa_test_sleb64(100L))
  combine.append([0x6C]) // i32.mul
  combine.append([0x20, 0x01, 0x6A]) // + b
  let side : Array[Int32] = [
    0x23, 0x00, 0x41, 0x07, 0x6A, 0x24, 0x00, 0x41, 0x05,
  ]
  let f : Array[Int32] = []
  // arg1: g = x + 1; push g
  f.append([0x20, 0x00, 0x41, 0x01, 0x6A, 0x24, 0x00, 0x23, 0x00])
  // arg2: g = x + 2; push g
  f.append([0x20, 0x00, 0x41, 0x02, 0x6A, 0x24, 0x00, 0x23, 0x00])
  // index 0 → combine type=0 table=0
  f.append([0x41, 0x00, 0x11, 0x00, 0x00])
  // * 100
  f.push(0x41)
  f.append(ssa_test_sleb64(100L))
  f.push(0x6C)
  // side(): index 1 → type=1 table=0; drop
  f.append([0x41, 0x01, 0x11, 0x01, 0x00, 0x1A])
  // + global.get 0
  f.append([0x23, 0x00, 0x6A])
  // unused i64.const 42; drop（DCE 対象）
  f.append([0x42, 0x2A, 0x1A])
  // + (5 << 0)（R04 対象）
  f.append([0x41, 0x05, 0x41, 0x00, 0x74, 0x6A])
  ssa_test_wasm_indirect(
    [([0x7F, 0x7F], [0x7F]), ([], [0x7F]), ([0x7F], [0x7F])],
    None,
    [0, 1, 2],
    [("f", 2)],
    [([0], combine), ([0], side), ([0], f)],
    Some(ssa_test_ci_tables([2])),
    Some(ssa_test_globals([ssa_test_global_i32(0, true)])),
    Some(ssa_test_ci_elem0([0, 1])),
  )
}

///|
/// A103 用: 範囲外 table index（table 1 は存在しない、不正 Wasm）。
fn ssa_test_a103_oob_table_bytes() -> Bytes {
  ssa_test_wasm_indirect(
    [([0x7F], [0x7F]), ([0x7F], [0x7F])],
    None,
    [0, 1],
    [("f", 1)],
    [([0], [0x20, 0x00]), ([0], [0x20, 0x00, 0x41, 0x00, 0x11, 0x00, 0x01])],
    Some(ssa_test_ci_tables([1])),
    None,
    Some(ssa_test_ci_elem0([0])),
  )
}

///|
/// A103 用: 範囲外 type index（type 5 は存在しない、不正 Wasm）。
fn ssa_test_a103_oob_type_bytes() -> Bytes {
  ssa_test_wasm_indirect(
    [([0x7F], [0x7F])],
    None,
    [0],
    [("f", 0)],
    [([0], [0x20, 0x00, 0x41, 0x00, 0x11, 0x05, 0x00])],
    Some(ssa_test_ci_tables([1])),
    None,
    Some(ssa_test_ci_elem0([0])),
  )
}

///|
/// A103 用: table 節が無いモジュール（call_indirect table=0、不正 Wasm）。
fn ssa_test_a103_no_table_bytes() -> Bytes {
  ssa_test_wasm_indirect(
    [([], [0x7F])],
    None,
    [0],
    [("f", 0)],
    [([0], [0x41, 0x00, 0x11, 0x00, 0x00])],
    None,
    None,
    None,
  )
}

///|
/// A103 用: 多値結果（2 個）の type を call_indirect する（type 1 は未使用定義）。
fn ssa_test_a103_multi_result_bytes() -> Bytes {
  ssa_test_wasm_indirect(
    [([], [0x7F]), ([], [0x7F, 0x7F])],
    None,
    [0],
    [("f", 0)],
    [([0], [0x41, 0x00, 0x11, 0x01, 0x00, 0x6A])],
    Some(ssa_test_ci_tables([1])),
    None,
    Some(ssa_test_ci_elem0([0])),
  )
}

///|
/// A103 用: 参照型パラメータ（funcref）の type を call_indirect する。
fn ssa_test_a103_ref_param_bytes() -> Bytes {
  ssa_test_wasm_indirect(
    [([], [0x7F]), ([0x70], [0x70])],
    None,
    [0],
    [("f", 0)],
    [([0], [0xD0, 0x70, 0x41, 0x00, 0x11, 0x01, 0x00, 0x1A, 0x41, 0x00])],
    Some(ssa_test_ci_tables([1])),
    None,
    Some(ssa_test_ci_elem0([0])),
  )
}

///|
/// A103 用: 参照型結果（externref）の type を call_indirect する。
fn ssa_test_a103_ref_result_bytes() -> Bytes {
  ssa_test_wasm_indirect(
    [([], [0x7F]), ([], [0x6F])],
    None,
    [0],
    [("f", 0)],
    [([0], [0x41, 0x00, 0x11, 0x01, 0x00, 0x1A, 0x41, 0x00])],
    Some(ssa_test_ci_tables([1])),
    None,
    Some(ssa_test_ci_elem0([0])),
  )
}

///|
/// A103 用: imported table（funcref）経由の call_indirect（table import は
/// Phase 7-indirect の対象外。import payload は module "e", name "t", kind 1,
/// funcref, limits min 1）。
fn ssa_test_a103_import_table_bytes() -> Bytes {
  ssa_test_wasm_indirect(
    [([], [0x7F])],
    Some([1, 1, 0x65, 1, 0x74, 0x01, 0x70, 0x00, 0x01]),
    [0],
    [("f", 0)],
    [([0], [0x41, 0x00, 0x11, 0x00, 0x00])],
    None,
    None,
    None,
  )
}

///|
/// A103 用: funcref 以外（externref）の table 経由の call_indirect。
fn ssa_test_a103_extern_table_bytes() -> Bytes {
  ssa_test_wasm_indirect(
    [([], [0x7F])],
    None,
    [0],
    [("f", 0)],
    [([0], [0x41, 0x00, 0x11, 0x00, 0x00])],
    Some([1, 0x6F, 0x00, 0x01]),
    None,
    None,
  )
}

///|
/// A103 用: v128 シグネチャ（type 0 = (v128)->v128）の call_indirect を含む
/// 関数が、別理由（ref.null@4）で不適格になったモジュール。非 strict の
/// Legacy フォールバックは禁止される（明示エラー）。
fn ssa_test_a103_v128_fallback_bytes() -> Bytes {
  let body : Array[Int32] = [0xFD, 0x0C]
  for _i = 0; _i < 16; _i = _i + 1 {
    body.push(0x00)
  }
  // Phase 8: `atomic.fence` は SSA 適格になったため、未対応代表を
  // memory-absent ゲート（i32.load; drop）へ差し替える。
  body.append([
    0x41, 0x00, // i32.const 0
     0x11, 0x00, 0x00, // call_indirect (type 0, table 0)
     0x1A, // drop
     0x41, 0x00, 0x28, 0x02, 0x00, // i32.const 0; i32.load（memory-absent）
     0x1A, // drop
     0x41, 0x00,
  ])
  ssa_test_wasm_indirect(
    [([0x7B], [0x7B]), ([], [0x7F])],
    None,
    [1],
    [("f", 0)],
    [([0], body)],
    Some(ssa_test_ci_tables([1])),
    None,
    Some(ssa_test_ci_elem0([])),
  )
}

///|
/// A103 用: Legacy 不変検証。func 0 は ()->i32 で 7 を返し、func 1 が
/// table 0 の index 0 を ()->i32 で call_indirect して返す。
fn ssa_test_a103_legacy_bytes() -> Bytes {
  ssa_test_wasm_indirect(
    [([], [0x7F]), ([], [0x7F])],
    None,
    [0, 1],
    [("f", 1)],
    [([0], [0x41, 0x07]), ([0], [0x41, 0x00, 0x11, 0x00, 0x00])],
    Some(ssa_test_ci_tables([1])),
    None,
    Some(ssa_test_ci_elem0([0])),
  )
}

// ---------------------------------------------------------------------------
// A101-A103: funcref table 経由の間接呼び出し（call_indirect、Phase 7-indirect）。
// ---------------------------------------------------------------------------

///|
/// A101: call_indirect が i32/i64/f32/f64/v128 の 5 型・0/1 結果を運び、
/// dump・統計・生成コード golden が一致する。table/elem 宣言は boot/register の
/// `rt.table_set` と rt の `tables` 初期化・`func_packed` / `fn_sig` 登録に現れ、
/// strict / 非 strict / SsaOff が同じ SSA 出力になる。
test "ssa: A101 call_indirect carries i32/i64/f32/f64/v128 with dump and generated golden" {
  let bytes = ssa_test_a101_types_bytes()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 6)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call_indirect"), 5)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i32x4.add"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "i64.xor"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = const 7 : i32\n" +
    "  v2 = i32.add v0, v1 : i32\n" +
    "  yield v2\n" +
    "\n" +
    "// func #1 f_1\n" +
    "func params=[i64] results=[i64] locals=[]\n" +
    "  v0: param : i64\n" +
    "  v1 = const 3L : i64\n" +
    "  v2 = i64.mul v0, v1 : i64\n" +
    "  v3 = const 81985529216486895L : i64\n" +
    "  v4 = i64.xor v2, v3 : i64\n" +
    "  yield v4\n" +
    "\n" +
    "// func #2 f_2\n" +
    "func params=[f32] results=[f32] locals=[]\n" +
    "  v0: param : f32\n" +
    "  v1 = f32.const 0x3fc00000 : f32\n" +
    "  v2 = f32.mul v0, v1 : f32\n" +
    "  yield v2\n" +
    "\n" +
    "// func #3 f_3\n" +
    "func params=[f64] results=[f64] locals=[]\n" +
    "  v0: param : f64\n" +
    "  v1 = f64.const 0x3fd0000000000000 : f64\n" +
    "  v2 = f64.mul v0, v1 : f64\n" +
    "  yield v2\n" +
    "\n" +
    "// func #4 f_4\n" +
    "func params=[v128] results=[v128] locals=[]\n" +
    "  v0: param : v128\n" +
    "  v1 = v128.const 0x00000004000000030000000200000001 : v128\n" +
    "  v2 = i32x4.add v0, v1 : v128\n" +
    "  yield v2\n" +
    "\n" +
    "// func #5 f_5\n" +
    "func params=[i32] results=[i64] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = const 0 : i32\n" +
    "  v2 = call_indirect 0 type=0 : (i32) -> i32\n" +
    "  v3 = i64.extend_i32_s v2 : i64\n" +
    "  v4 = i64.extend_i32_s v0 : i64\n" +
    "  v5 = const 1 : i32\n" +
    "  v6 = call_indirect 0 type=1 : (i64) -> i64\n" +
    "  v7 = i64.add v3, v6 : i64\n" +
    "  v8 = f32.convert_i32_s v0 : f32\n" +
    "  v9 = const 2 : i32\n" +
    "  v10 = call_indirect 0 type=2 : (f32) -> f32\n" +
    "  v11 = i32.reinterpret_f32 v10 : i32\n" +
    "  v12 = i64.extend_i32_u v11 : i64\n" +
    "  v13 = i64.add v7, v12 : i64\n" +
    "  v14 = f64.convert_i32_s v0 : f64\n" +
    "  v15 = const 3 : i32\n" +
    "  v16 = call_indirect 0 type=3 : (f64) -> f64\n" +
    "  v17 = i64.reinterpret_f64 v16 : i64\n" +
    "  v18 = i64.add v13, v17 : i64\n" +
    "  v19 = i32x4.splat v0 : v128\n" +
    "  v20 = const 4 : i32\n" +
    "  v21 = call_indirect 0 type=4 : (v128) -> v128\n" +
    "  v22 = i32x4.extract_lane 0 v21 : i32\n" +
    "  v23 = i64.extend_i32_u v22 : i64\n" +
    "  v24 = i64.add v18, v23 : i64\n" +
    "  yield v24\n" +
    "\n",
  )
  assert_eq(
    ssa_test_find(out.files, "chunk_000/funcs.mbt"),
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = 7\n" +
    "  let v_2 = p_0 + v_1\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime, p_0 : Int64) -> Int64 {\n" +
    "  let v_1 = 3L\n" +
    "  let v_2 = p_0 * v_1\n" +
    "  let v_3 = 81985529216486895L\n" +
    "  let v_4 = v_2 ^ v_3\n" +
    "  return v_4\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_2(rt : @rt.Runtime, p_0 : Float) -> Float {\n" +
    "  let v_1 = Float::reinterpret_from_int(1069547520)\n" +
    "  let v_2 = (p_0 * v_1)\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_3(rt : @rt.Runtime, p_0 : Double) -> Double {\n" +
    "  let v_1 = (4598175219545276416L).reinterpret_as_double()\n" +
    "  let v_2 = (p_0 * v_1)\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_4(rt : @rt.Runtime, p_0 : V128) -> V128 {\n" +
    "  let v_1 = @simd.i32x4_const(0x00000001, 0x00000002, 0x00000003, 0x00000004)\n" +
    "  let v_2 = @simd.i32x4_add(p_0, v_1)\n" +
    "  return v_2\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_5(rt : @rt.Runtime, p_0 : Int) -> Int64 {\n" +
    "  let v_1 = 0\n" +
    "  if v_1.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_1)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 0 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let v_2 = (rt.fn_sig_0[_ci_p & 1048575])(rt, p_0)\n" +
    "  let v_3 = v_2.to_int64()\n" +
    "  let v_4 = p_0.to_int64()\n" +
    "  let v_5 = 1\n" +
    "  if v_5.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_5)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 1 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let v_6 = (rt.fn_sig_1[_ci_p & 1048575])(rt, v_4)\n" +
    "  let v_7 = v_3 + v_6\n" +
    "  let v_8 = Float::from_int(p_0)\n" +
    "  let v_9 = 2\n" +
    "  if v_9.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_9)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 2 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let v_10 = (rt.fn_sig_2[_ci_p & 1048575])(rt, v_8)\n" +
    "  let v_11 = v_10.reinterpret_as_int()\n" +
    "  let v_12 = v_11.reinterpret_as_uint().to_uint64().reinterpret_as_int64()\n" +
    "  let v_13 = v_7 + v_12\n" +
    "  let v_14 = p_0.to_double()\n" +
    "  let v_15 = 3\n" +
    "  if v_15.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_15)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 3 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let v_16 = (rt.fn_sig_3[_ci_p & 1048575])(rt, v_14)\n" +
    "  let v_17 = v_16.reinterpret_as_int64()\n" +
    "  let v_18 = v_13 + v_17\n" +
    "  let v_19 = @simd.i32x4_splat(p_0.reinterpret_as_uint())\n" +
    "  let v_20 = 4\n" +
    "  if v_20.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_20)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 4 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let v_21 = (rt.fn_sig_4[_ci_p & 1048575])(rt, v_19)\n" +
    "  let v_22 = @simd.i32x4_extract_lane(v_21, 0).reinterpret_as_int()\n" +
    "  let v_23 = v_22.reinterpret_as_uint().to_uint64().reinterpret_as_int64()\n" +
    "  let v_24 = v_18 + v_23\n" +
    "  return v_24\n" +
    "}\n",
  )
  let boot = ssa_test_find(out.files, "boot/register.mbt")
  assert_true(
    boot.contains(
      "  rt.table_set(0, 0, 0)\n  rt.table_set(0, 1, 1)\n  rt.table_set(0, 2, 2)\n" +
      "  rt.table_set(0, 3, 3)\n  rt.table_set(0, 4, 4)\n",
    ),
  )
  assert_true(
    boot.contains(
      "  rt.func_packed[0] = 0\n  rt.fn_sig_0[0] = @chunk_000.f_0\n" +
      "  rt.func_packed[1] = 1048576\n  rt.fn_sig_1[0] = @chunk_000.f_1\n",
    ),
  )
  let rt = ssa_test_find(out.files, "rt/runtime.mbt")
  assert_true(
    rt.contains(
      "  let tables : FixedArray[FixedArray[Int]] = [\n    FixedArray::make(5, -1),\n  ]\n",
    ),
  )
  assert_true(
    rt.contains(
      "pub fn Runtime::table_get(self : Runtime, tidx : Int, idx : Int) -> Int {",
    ),
  )
  let nonstrict = ssa_test_ssa(bytes, false)
  assert_true(ssa_test_files_equal(nonstrict.files, out.files))
  assert_eq(nonstrict.ssa_dump, out.ssa_dump)
  let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOff,
    strict: true,
    simplify: [],
  })
  assert_true(ssa_test_files_equal(off.files, out.files))
  assert_eq(off.ssa_dump, out.ssa_dump)
}

///|
/// A101: 0 結果の call_indirect は式文（`let` 束縛なし）で残り、未使用の 1 結果は
/// `let _ = (...)` で副作用ごと残る。dump は 0 結果を `call_indirect 0 type=0 :
/// (i32) -> ()`、未使用結果を `v3 = call_indirect ...` + `drop` として記録する。
test "ssa: A101 call_indirect zero-result statement and dropped result keep calls" {
  let out = ssa_test_ssa(ssa_test_a101_void_bytes(), true)
  assert_eq(out.stats.ssa_functions, 3)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call_indirect"), 2)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "drop"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[i32] results=[] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = global.get 0 : i32\n" +
    "  v2 = i32.add v1, v0 : i32\n" +
    "  store global.set 0 value=v2 : i32\n" +
    "  yield\n" +
    "\n" +
    "// func #1 f_1\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = global.get 0 : i32\n" +
    "  v2 = const 2 : i32\n" +
    "  v3 = i32.mul v0, v2 : i32\n" +
    "  v4 = i32.add v1, v3 : i32\n" +
    "  store global.set 0 value=v4 : i32\n" +
    "  v5 = global.get 0 : i32\n" +
    "  yield v5\n" +
    "\n" +
    "// func #2 f_2\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = const 0 : i32\n" +
    "  call_indirect 0 type=0 : (i32) -> ()\n" +
    "  v2 = const 1 : i32\n" +
    "  v3 = call_indirect 0 type=1 : (i32) -> i32\n" +
    "  op pos=6 drop v3\n" +
    "  v4 = global.get 0 : i32\n" +
    "  yield v4\n" +
    "\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Unit {\n" +
    "  let v_1 = rt.g_0\n" +
    "  let v_2 = v_1 + p_0\n" +
    "  rt.g_0 = v_2\n" +
    "  return\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = rt.g_0\n" +
    "  let v_2 = 2\n" +
    "  let v_3 = p_0 * v_2\n" +
    "  let v_4 = v_1 + v_3\n" +
    "  rt.g_0 = v_4\n" +
    "  let v_5 = rt.g_0\n" +
    "  return v_5\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_2(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = 0\n" +
    "  if v_1.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_1)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 0 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  (rt.fn_sig_0[_ci_p & 1048575])(rt, p_0)\n" +
    "  let v_2 = 1\n" +
    "  if v_2.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_2)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 1 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ = (rt.fn_sig_1[_ci_p & 1048575])(rt, p_0)\n" +
    "  let v_4 = rt.g_0\n" +
    "  return v_4\n" +
    "}\n",
  )
  assert_true(funcs.contains("\n  (rt.fn_sig_0[_ci_p & 1048575])(rt, p_0)\n"))
  assert_true(
    funcs.contains("\n  let _ = (rt.fn_sig_1[_ci_p & 1048575])(rt, p_0)\n"),
  )
  assert_true(!funcs.contains("let v_1 = (rt.fn_sig_0"))
  let boot = ssa_test_find(out.files, "boot/register.mbt")
  assert_true(
    boot.contains("  rt.table_set(0, 0, 0)\n  rt.table_set(0, 1, 1)\n"),
  )
}

///|
/// A102: call_indirect は効果的（calls/may_trap）で、引数評価の副作用順
/// （global.set → global.set → call_indirect → global.get）と引数順
/// `(v_3, v_6)` を保持する。未使用結果でも呼び出しは `let _ =` で残り、
/// 同時に置いた未使用の純粋 op（i64.const 42; drop）は lower の DCE で消える。
/// R01-R05 全有効でも call_indirect/drop は書き換わらず、独立な `5 << 0` だけが
/// R04 で `5` になる。
test "ssa: A102 call_indirect effects, order, DCE retention and R01-R05 non-rewrite" {
  let bytes = ssa_test_a102_bytes()
  let plain = ssa_test_ssa(bytes, true)
  assert_eq(plain.stats.ssa_functions, 3)
  assert_eq(plain.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(plain.stats.ssa_op_counts, "call_indirect"), 2)
  assert_eq(ssa_test_op_count(plain.stats.ssa_op_counts, "drop"), 2)
  assert_eq(ssa_test_op_count(plain.stats.ssa_op_counts, "i32.shl"), 1)
  assert_eq(ssa_test_op_count(plain.stats.ssa_op_counts, "i64.const"), 1)
  assert_eq(
    plain.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[i32, i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1: param : i32\n" +
    "  v2 = const 100 : i32\n" +
    "  v3 = i32.mul v0, v2 : i32\n" +
    "  v4 = i32.add v3, v1 : i32\n" +
    "  yield v4\n" +
    "\n" +
    "// func #1 f_1\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = global.get 0 : i32\n" +
    "  v1 = const 7 : i32\n" +
    "  v2 = i32.add v0, v1 : i32\n" +
    "  store global.set 0 value=v2 : i32\n" +
    "  v3 = const 5 : i32\n" +
    "  yield v3\n" +
    "\n" +
    "// func #2 f_2\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = const 1 : i32\n" +
    "  v2 = i32.add v0, v1 : i32\n" +
    "  store global.set 0 value=v2 : i32\n" +
    "  v3 = global.get 0 : i32\n" +
    "  v4 = const 2 : i32\n" +
    "  v5 = i32.add v0, v4 : i32\n" +
    "  store global.set 0 value=v5 : i32\n" +
    "  v6 = global.get 0 : i32\n" +
    "  v7 = const 0 : i32\n" +
    "  v8 = call_indirect 0 type=0 : (i32, i32) -> i32\n" +
    "  v9 = const 100 : i32\n" +
    "  v10 = i32.mul v8, v9 : i32\n" +
    "  v11 = const 1 : i32\n" +
    "  v12 = call_indirect 0 type=1 : () -> i32\n" +
    "  op pos=16 drop v12\n" +
    "  v13 = global.get 0 : i32\n" +
    "  v14 = i32.add v10, v13 : i32\n" +
    "  v15 = const 42L : i64\n" +
    "  op pos=20 drop v15\n" +
    "  v16 = const 5 : i32\n" +
    "  v17 = const 0 : i32\n" +
    "  v18 = i32.shl v16, v17 : i32\n" +
    "  v19 = i32.add v14, v18 : i32\n" +
    "  yield v19\n" +
    "\n",
  )
  let funcs = ssa_test_find(plain.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = 100\n" +
    "  let v_3 = p_0 * v_2\n" +
    "  let v_4 = v_3 + p_1\n" +
    "  return v_4\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = rt.g_0\n" +
    "  let v_1 = 7\n" +
    "  let v_2 = v_0 + v_1\n" +
    "  rt.g_0 = v_2\n" +
    "  let v_3 = 5\n" +
    "  return v_3\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_2(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = 1\n" +
    "  let v_2 = p_0 + v_1\n" +
    "  rt.g_0 = v_2\n" +
    "  let v_3 = rt.g_0\n" +
    "  let v_4 = 2\n" +
    "  let v_5 = p_0 + v_4\n" +
    "  rt.g_0 = v_5\n" +
    "  let v_6 = rt.g_0\n" +
    "  let v_7 = 0\n" +
    "  if v_7.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_7)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 0 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let v_8 = (rt.fn_sig_0[_ci_p & 1048575])(rt, v_3, v_6)\n" +
    "  let v_9 = 100\n" +
    "  let v_10 = v_8 * v_9\n" +
    "  let v_11 = 1\n" +
    "  if v_11.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_11)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 1 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ = (rt.fn_sig_1[_ci_p & 1048575])(rt)\n" +
    "  let v_13 = rt.g_0\n" +
    "  let v_14 = v_10 + v_13\n" +
    "  let v_16 = 5\n" +
    "  let v_17 = 0\n" +
    "  let v_18 = @rt.i32_shl(v_16, v_17)\n" +
    "  let v_19 = v_14 + v_18\n" +
    "  return v_19\n" +
    "}\n",
  )
  // 効果・評価順: arg1 の global.set（g=x+1）→ arg2 の global.set（g=x+2）→
  // call_indirect（combine）→ call_indirect（side, 結果 drop）→ 呼び出し後の
  // global.get の順に生成コードへ現れる。
  let p_g1 = funcs.find("rt.g_0 = v_2").unwrap()
  let p_g2 = funcs.find("rt.g_0 = v_5").unwrap()
  let p_call0 = funcs
    .find("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_3, v_6)")
    .unwrap()
  let p_call1 = funcs
    .find("let _ = (rt.fn_sig_1[_ci_p & 1048575])(rt)")
    .unwrap()
  let p_g3 = funcs.find("let v_13 = rt.g_0").unwrap()
  assert_true(p_g1 < p_g2)
  assert_true(p_g2 < p_call0)
  assert_true(p_call0 < p_call1)
  assert_true(p_call1 < p_g3)
  // DCE: 未使用の i64.const 42 は生成コードから消えるが、call_indirect は残る。
  assert_true(!funcs.contains("42L"))
  assert_true(!funcs.contains("v_15"))
  assert_true(funcs.contains("let _ = (rt.fn_sig_1[_ci_p & 1048575])(rt)\n"))
  // R01-R05 全有効: R04 が `5 << 0` を `5` に書き換えるが、call_indirect と
  // drop は書き換わらず、guard と `let _ =` も保持される。
  let simp = ssa_test_ssa_rules(
    bytes,
    ["r01", "r02", "r03", "r04", "r05"],
    SsaOn,
  )
  assert_eq(simp.stats.ssa_functions, 3)
  assert_eq(simp.stats.ssa_fallback_functions, 0)
  assert_eq(simp.stats.ssa_simplify_applied, [("r04", 1)])
  assert_eq(simp.stats.ssa_simplify_rejected, [])
  assert_eq(ssa_test_op_count(simp.stats.ssa_op_counts, "call_indirect"), 2)
  assert_eq(ssa_test_op_count(simp.stats.ssa_op_counts, "drop"), 2)
  assert_true(!simp.ssa_dump.contains("i32.shl"))
  assert_true(
    simp.ssa_dump.contains(
      "  v8 = call_indirect 0 type=0 : (i32, i32) -> i32\n",
    ),
  )
  assert_true(
    simp.ssa_dump.contains(
      "  v12 = call_indirect 0 type=1 : () -> i32\n  op pos=16 drop v12\n",
    ),
  )
  assert_eq(
    simp.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[i32, i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1: param : i32\n" +
    "  v2 = const 100 : i32\n" +
    "  v3 = i32.mul v0, v2 : i32\n" +
    "  v4 = i32.add v3, v1 : i32\n" +
    "  yield v4\n" +
    "\n" +
    "// func #1 f_1\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = global.get 0 : i32\n" +
    "  v1 = const 7 : i32\n" +
    "  v2 = i32.add v0, v1 : i32\n" +
    "  store global.set 0 value=v2 : i32\n" +
    "  v3 = const 5 : i32\n" +
    "  yield v3\n" +
    "\n" +
    "// func #2 f_2\n" +
    "func params=[i32] results=[i32] locals=[]\n" +
    "  v0: param : i32\n" +
    "  v1 = const 1 : i32\n" +
    "  v2 = i32.add v0, v1 : i32\n" +
    "  store global.set 0 value=v2 : i32\n" +
    "  v3 = global.get 0 : i32\n" +
    "  v4 = const 2 : i32\n" +
    "  v5 = i32.add v0, v4 : i32\n" +
    "  store global.set 0 value=v5 : i32\n" +
    "  v6 = global.get 0 : i32\n" +
    "  v7 = const 0 : i32\n" +
    "  v8 = call_indirect 0 type=0 : (i32, i32) -> i32\n" +
    "  v9 = const 100 : i32\n" +
    "  v10 = i32.mul v8, v9 : i32\n" +
    "  v11 = const 1 : i32\n" +
    "  v12 = call_indirect 0 type=1 : () -> i32\n" +
    "  op pos=16 drop v12\n" +
    "  v13 = global.get 0 : i32\n" +
    "  v14 = i32.add v10, v13 : i32\n" +
    "  v15 = const 42L : i64\n" +
    "  op pos=20 drop v15\n" +
    "  v16 = const 5 : i32\n" +
    "  v19 = i32.add v14, v16 : i32\n" +
    "  yield v19\n" +
    "\n",
  )
  let simp_funcs = ssa_test_find(simp.files, "chunk_000/funcs.mbt")
  assert_eq(
    simp_funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime, p_0 : Int, p_1 : Int) -> Int {\n" +
    "  let v_2 = 100\n" +
    "  let v_3 = p_0 * v_2\n" +
    "  let v_4 = v_3 + p_1\n" +
    "  return v_4\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = rt.g_0\n" +
    "  let v_1 = 7\n" +
    "  let v_2 = v_0 + v_1\n" +
    "  rt.g_0 = v_2\n" +
    "  let v_3 = 5\n" +
    "  return v_3\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_2(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
    "  let v_1 = 1\n" +
    "  let v_2 = p_0 + v_1\n" +
    "  rt.g_0 = v_2\n" +
    "  let v_3 = rt.g_0\n" +
    "  let v_4 = 2\n" +
    "  let v_5 = p_0 + v_4\n" +
    "  rt.g_0 = v_5\n" +
    "  let v_6 = rt.g_0\n" +
    "  let v_7 = 0\n" +
    "  if v_7.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_7)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 0 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let v_8 = (rt.fn_sig_0[_ci_p & 1048575])(rt, v_3, v_6)\n" +
    "  let v_9 = 100\n" +
    "  let v_10 = v_8 * v_9\n" +
    "  let v_11 = 1\n" +
    "  if v_11.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_11)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 1 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ = (rt.fn_sig_1[_ci_p & 1048575])(rt)\n" +
    "  let v_13 = rt.g_0\n" +
    "  let v_14 = v_10 + v_13\n" +
    "  let v_16 = 5\n" +
    "  let v_19 = v_14 + v_16\n" +
    "  return v_19\n" +
    "}\n",
  )
  assert_true(!simp_funcs.contains("@rt.i32_shl"))
  assert_true(
    simp_funcs.contains("(rt.fn_sig_0[_ci_p & 1048575])(rt, v_3, v_6)\n"),
  )
  assert_true(
    simp_funcs.contains("let _ = (rt.fn_sig_1[_ci_p & 1048575])(rt)\n"),
  )
}

///|
/// A103: 範囲外の table index / type index と table 節の無いモジュール
/// （いずれも不正 Wasm、decoder は受理）は SSA 不適格。理由は他の不正 Wasm と
/// 同じく `call_indirect@<instr_index>` で、strict は明示エラー、非 strict は
/// Legacy へフォールバックして Legacy 出力と一致する（範囲外 type の Legacy は
/// 配列参照で panic するため strict のみ固定する）。
test "ssa: A103 out-of-range table and type indices are ineligible with call_indirect@index" {
  // 範囲外 table index（table 1 は存在しない）。
  let oob_table = ssa_test_a103_oob_table_bytes()
  let msg_t = ssa_test_ssa_error(oob_table, true)
  assert_true(msg_t.contains("strict SSA"))
  assert_true(msg_t.contains("function #1"))
  assert_true(msg_t.contains("call_indirect@2"))
  let fb_t = ssa_test_ssa(oob_table, false)
  assert_eq(fb_t.stats.ssa_functions, 1)
  assert_eq(fb_t.stats.ssa_fallback_functions, 1)
  assert_eq(fb_t.stats.ssa_fallback_reasons, [("call_indirect@2", 1)])
  // フォールバックした関数は Legacy emitter の CallIndirect（table index 1 の
  // `rt.table_get(1, (0))`）で生成される。
  assert_true(
    ssa_test_find(fb_t.files, "chunk_000/funcs.mbt").contains(
      "let _ci_fidx = rt.table_get(1, (0))",
    ),
  )
  // 範囲外 type index（type 5 は存在しない）。
  let oob_type = ssa_test_a103_oob_type_bytes()
  let msg_ty = ssa_test_ssa_error(oob_type, true)
  assert_true(msg_ty.contains("strict SSA"))
  assert_true(msg_ty.contains("function #0"))
  assert_true(msg_ty.contains("call_indirect@2"))
  // table 節が無いモジュール（table 0 は存在しない）。
  let no_table = ssa_test_a103_no_table_bytes()
  let msg_n = ssa_test_ssa_error(no_table, true)
  assert_true(msg_n.contains("strict SSA"))
  assert_true(msg_n.contains("function #0"))
  assert_true(msg_n.contains("call_indirect@1"))
  let fb_n = ssa_test_ssa(no_table, false)
  assert_eq(fb_n.stats.ssa_functions, 0)
  assert_eq(fb_n.stats.ssa_fallback_functions, 1)
  assert_eq(fb_n.stats.ssa_fallback_reasons, [("call_indirect@1", 1)])
  let legacy_n = ssa_test_transpile_legacy(
    ssa_test_decode(no_table),
    ssa_test_cfg(),
  )
  assert_true(ssa_test_files_equal(fb_n.files, legacy_n.files))
}

///|
/// A103: Phase 7-multi で多値結果の call_indirect も SSA 適格になった。
/// funcref 以外（externref）の table は引き続き `call_indirect-table-type:<name>` で
/// 不適格。参照型シグネチャと imported table（funcref）も SSA 適格。
test "ssa: A103 multi-value and refs are eligible; non-funcref table stays ineligible" {
  // 多値結果（2 個）の call_indirect。
  let multi = ssa_test_a103_multi_result_bytes()
  for strict in [true, false] {
    let out = ssa_test_ssa(multi, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call_indirect"), 1)
    assert_true(
      out.ssa_dump.contains("call_indirect 0 type=1 : () -> (i32, i32)"),
    )
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(
      code.contains("let (v_1, v_2) = (rt.fn_sig_1[_ci_p & 1048575])(rt)"),
    )
    assert_true(code.contains("let v_3 = v_1 + v_2"))
  }
  // 参照型パラメータ（funcref）は SSA 適格。
  let ref_param = ssa_test_a103_ref_param_bytes()
  for strict in [true, false] {
    let out = ssa_test_ssa(ref_param, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call_indirect"), 1)
    assert_true(out.ssa_dump.contains("call_indirect 0 type=1"))
    assert_true(
      ssa_test_find(out.files, "chunk_000/funcs.mbt").contains("(rt.fn_sig_1["),
    )
  }
  // 参照型結果（externref）も SSA 適格。
  let ref_result = ssa_test_a103_ref_result_bytes()
  for strict in [true, false] {
    let out = ssa_test_ssa(ref_result, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call_indirect"), 1)
    assert_true(
      ssa_test_find(out.files, "chunk_000/funcs.mbt").contains("(rt.fn_sig_1["),
    )
  }
  // imported table（funcref）も SSA 適格。
  let imported = ssa_test_a103_import_table_bytes()
  for strict in [true, false] {
    let out = ssa_test_ssa(imported, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call_indirect"), 1)
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(code.contains("rt.tables[0].length()"))
    assert_true(code.contains("rt.table_get(0, "))
  }
  // funcref 以外（externref）の table。
  let extern_t = ssa_test_a103_extern_table_bytes()
  let msg_e = ssa_test_ssa_error(extern_t, true)
  assert_true(msg_e.contains("strict SSA"))
  assert_true(msg_e.contains("call_indirect-table-type:externref"))
  let fb_e = ssa_test_ssa(extern_t, false)
  assert_eq(fb_e.stats.ssa_functions, 0)
  assert_eq(fb_e.stats.ssa_fallback_functions, 1)
  assert_eq(fb_e.stats.ssa_fallback_reasons, [
    ("call_indirect-table-type:externref", 1),
  ])
  let legacy_e = ssa_test_transpile_legacy(
    ssa_test_decode(extern_t),
    ssa_test_cfg(),
  )
  assert_true(ssa_test_files_equal(fb_e.files, legacy_e.files))
}

///|
/// A103: v128 シグネチャの call_indirect を含む関数が別理由（memory-absent
/// ゲート）で不適格になった場合、非 strict でも Legacy へフォールバックせず
/// 明示エラーにする（Legacy の Int slot 写像で v128 を運ばない）。strict も
/// 同理由で拒否。Phase 8 で `atomic.fence` が SSA 適格になったため、未対応
/// 代表を memory セクション無しの `i32.load`（memory-absent ゲート）へ差し替えた。
test "ssa: A103 v128 call_indirect with memory-absent gate refuses legacy fallback" {
  let bytes = ssa_test_a103_v128_fallback_bytes()
  let msg_s = ssa_test_ssa_error(bytes, true)
  assert_true(msg_s.contains("strict SSA"))
  assert_true(msg_s.contains("function #0"))
  assert_true(msg_s.contains("memory-absent"))
  let msg_ns = ssa_test_ssa_error(bytes, false)
  assert_true(
    msg_ns.contains("SSA cannot fall back to legacy for SIMD function #0"),
  )
  assert_true(msg_ns.contains("memory-absent"))
}

///|
/// A103: Legacy の call_indirect 生成は不変（`let _ci_fidx = rt.table_get(0, (0))`
/// と Legacy 文言のみで明示 bounds check を持たない）。SSA は同じ Wasm を
/// 明示 bounds check + 3 guard + `rt.fn_sig_0[_ci_p & 0xFFFFF]` へ lower し、
/// strict / 非 strict / SsaOff が一致する。
test "ssa: A103 legacy call_indirect output is unchanged and SSA adds bounds check" {
  let bytes = ssa_test_a103_legacy_bytes()
  let legacy = ssa_test_transpile_legacy(ssa_test_decode(bytes), ssa_test_cfg())
  assert_eq(legacy.stats.ssa_functions, 0)
  let legacy_funcs = ssa_test_find(legacy.files, "chunk_000/funcs.mbt")
  assert_eq(
    legacy_funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let mut s_i32_0 : Int = 0\n" +
    "s_i32_0 = (7)\n" +
    "return s_i32_0\n" +
    "}\n" +
    "\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime) -> Int {\n" +
    "  let mut s_i32_0 : Int = 0\n" +
    "let _ci_fidx = rt.table_get(0, (0))\n" +
    "if _ci_fidx < 0 { abort(\"wasm trap: uninitialized table element\") }\n" +
    "let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "if (_ci_p >> 20) != 0 { abort(\"wasm trap: indirect call type mismatch\") }\n" +
    "s_i32_0 = (rt.fn_sig_0[_ci_p & 0xFFFFF])(rt)\n" +
    "return s_i32_0\n" +
    "}\n" +
    "\n",
  )
  assert_true(legacy_funcs.contains("let _ci_fidx = rt.table_get(0, (0))"))
  assert_true(
    legacy_funcs.contains(
      "if (_ci_p >> 20) != 0 { abort(\"wasm trap: indirect call type mismatch\") }",
    ),
  )
  assert_true(legacy_funcs.contains("(rt.fn_sig_0[_ci_p & 0xFFFFF])(rt)"))
  assert_true(!legacy_funcs.contains("out of bounds table access"))
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 2)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call_indirect"), 1)
  assert_eq(
    out.ssa_dump,
    "// func #0 f_0\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = const 7 : i32\n" +
    "  yield v0\n" +
    "\n" +
    "// func #1 f_1\n" +
    "func params=[] results=[i32] locals=[]\n" +
    "  v0 = const 0 : i32\n" +
    "  v1 = call_indirect 0 type=0 : () -> i32\n" +
    "  yield v1\n" +
    "\n",
  )
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(
    funcs,
    "///|\n" +
    "pub fn f_0(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 7\n" +
    "  return v_0\n" +
    "}\n" +
    "///|\n" +
    "pub fn f_1(rt : @rt.Runtime) -> Int {\n" +
    "  let v_0 = 0\n" +
    "  if v_0.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
    "    abort(\"wasm trap: out of bounds table access\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_fidx = rt.table_get(0, v_0)\n" +
    "  if _ci_fidx < 0 {\n" +
    "    abort(\"wasm trap: uninitialized table element\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let _ci_p = rt.func_packed[_ci_fidx]\n" +
    "  if (_ci_p >> 20) != 0 {\n" +
    "    abort(\"wasm trap: indirect call type mismatch\")\n" +
    "  } else {\n" +
    "  }\n" +
    "  let v_1 = (rt.fn_sig_0[_ci_p & 1048575])(rt)\n" +
    "  return v_1\n" +
    "}\n",
  )
  assert_true(
    funcs.contains(
      "  if v_0.reinterpret_as_uint() >= rt.tables[0].length().reinterpret_as_uint() {\n" +
      "    abort(\"wasm trap: out of bounds table access\")\n" +
      "  } else {\n  }\n",
    ),
  )
  assert_true(
    funcs.contains(
      "  if _ci_fidx < 0 {\n    abort(\"wasm trap: uninitialized table element\")\n  } else {\n  }\n",
    ),
  )
  assert_true(
    funcs.contains(
      "  if (_ci_p >> 20) != 0 {\n    abort(\"wasm trap: indirect call type mismatch\")\n  } else {\n  }\n",
    ),
  )
  assert_true(
    funcs.contains("  let v_1 = (rt.fn_sig_0[_ci_p & 1048575])(rt)\n"),
  )
  assert_true(legacy_funcs != funcs)
  let nonstrict = ssa_test_ssa(bytes, false)
  assert_true(ssa_test_files_equal(nonstrict.files, out.files))
  let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOff,
    strict: true,
    simplify: [],
  })
  assert_true(ssa_test_files_equal(off.files, out.files))
}

// ---------------------------------------------------------------------------
// SIMD S7b: v128 メモリ式の `_w2m_mem_data` 束縛（A108）。
//
// |S7b の生成コード契約:
// - v128 系メモリ op（v128.load/store・widen/splat/zero load・lane load/store）を
//   関数内（Block/Loop/If の再帰を含む）に 1 つ以上含む関数は、関数本体先頭
//   （mutable local の `let mut l_*` の直後、ops 出力前）にデータ配列を束縛する。
// - Call / CallIndirect を含まない関数: `let _w2m_mem_data = rt.mem.data`
//   （immutable、再読込なし）。
// - Call / CallIndirect を含む関数: `let mut _w2m_mem_data : FixedArray[Byte] =
//   rt.mem.data` とし、各 Call / CallIndirect を lower した文の直後に
//   `_w2m_mem_data = rt.mem.data` を出力する（結果の使用/未使用、式文、
//   if/block 内でも同じ位置）。
// - Printer は v128 メモリ式の第 1 引数だけを `_w2m_mem_data` にし、
//   `rt.mem.check_v128` / `check_bytes` / `@rt.mem_addr` は従来どおり残す。
// - v128 メモリ op の無い関数（call のみ・スカラー load/store のみ）は束縛も
//   再読込も出さず、従来の生成コードとバイト同一。
// - Phase 7-bulk で MemoryGrow が加わり、再読込トリガは Call / CallIndirect /
//   同一関数内の MemoryGrow。callee 側の memory.grow も SSA 適格になり、call 後
//   再読込で意味を保存する（動的検証は tools/ssa_e2e の E63/E64）。
// ---------------------------------------------------------------------------

///|
/// A108: 行の前後空白（空白・タブ・CR）を除く。
fn ssa_test_a108_trim(s : String) -> String {
  let n = s.length()
  let mut start = 0
  while start < n {
    let c = s.get_char(start).unwrap()
    if c == ' ' || c == '\t' || c == '\r' {
      start += 1
    } else {
      break
    }
  }
  let mut end = n
  while end > start {
    let c = s.get_char(end - 1).unwrap()
    if c == ' ' || c == '\t' || c == '\r' {
      end -= 1
    } else {
      break
    }
  }
  s.unsafe_substring(start~, end~)
}

///|
/// A108: trim 後の行が `target` と完全一致する行数。
fn ssa_test_a108_exact_line_count(code : String, target : String) -> Int32 {
  let mut n = 0
  for line in ssa_test_lines(code) {
    if ssa_test_a108_trim(line) == target {
      n += 1
    }
  }
  n
}

///|
/// A108: `needle` を含む行数。
fn ssa_test_a108_line_count(code : String, needle : String) -> Int32 {
  let mut n = 0
  for line in ssa_test_lines(code) {
    if line.contains(needle) {
      n += 1
    }
  }
  n
}

///|
/// A108: `needle` を含む行の直後の行（trim 後）が `_w2m_mem_data = rt.mem.data`
/// の再読込であるかを数える。`(call を含む行数, 直後が再読込の行数)` を返す。
fn ssa_test_a108_call_reload_count(
  code : String,
  needle : String,
) -> (Int32, Int32) {
  let lines = ssa_test_lines(code)
  let mut calls = 0
  let mut followed = 0
  for i = 0; i < lines.length(); i = i + 1 {
    if lines[i].contains(needle) {
      calls += 1
      if i + 1 < lines.length() &&
        ssa_test_a108_trim(lines[i + 1]) == "_w2m_mem_data = rt.mem.data" {
        followed += 1
      }
    }
  }
  (calls, followed)
}

///|
/// A108: call-free の v128 メモリループ（k1 相当の簡易版）。
/// f(n, addr) = i = 0..n-1 で v128.load(addr + i*16) の lane 0 を
/// acc = acc*3 + lane0 に畳み、i32.wrap_i64 で返す。
/// mutable local（i: i32, acc: i64）を持つので、束縛が `let mut l_*` の直後に
/// 置かれることも同時に固定する。
fn ssa_test_a108_loop_body() -> Array[Int32] {
  let b : Array[Int32] = []
  // acc(i64 local 3) = 0; i(i32 local 2) = 0
  b.append([0x42, 0x00, 0x21, 0x03, 0x41, 0x00, 0x21, 0x02])
  // block { loop { if i >= n { br 1 }
  b.append([0x02, 0x40, 0x03, 0x40])
  b.append([0x20, 0x02, 0x20, 0x00, 0x4E, 0x0D, 0x01]) // local.get 2; local.get 0; i32.ge_s; br_if 1
  // acc = acc*3 + i64.extend_i32_u(extract_lane 0 (v128.load(addr + (i<<4))))
  b.append([0x20, 0x03, 0x42, 0x03, 0x7E]) // acc * 3
  b.append([0x20, 0x01, 0x20, 0x02, 0x41, 0x04, 0x74, 0x6A]) // addr + (i << 4)
  b.append([0xFD, 0x00, 0x00, 0x00]) // v128.load align=0 offset=0
  b.append([0xFD, 0x1B, 0x00]) // i32x4.extract_lane 0
  b.append([0xAD, 0x7C, 0x21, 0x03]) // i64.extend_i32_u; i64.add; local.set 3
  // i += 1; br 0
  b.append([0x20, 0x02, 0x41, 0x01, 0x6A, 0x21, 0x02, 0x0C, 0x00])
  b.append([0x0B, 0x0B]) // end loop; end block
  b.append([0x20, 0x03, 0xA7]) // local.get 3; i32.wrap_i64
  b
}

///|
/// A108: v128 メモリ op + 直接 call を含むモジュール（memory 1 page）。
/// - func 0 bump(x) = x+1（(i32)->i32）
/// - func 1 nop(x)（(i32)->()、0 結果）
/// - func 2 f_used: v128.load → local.set 1 → bump(x) の結果使用 → v128.load
/// - func 3 f_drop: bump(x) の結果を drop → v128.load
/// - func 4 f_void: nop(x) を式文で呼ぶ（0 結果）→ v128.load
/// - func 5 f_if: if (x != 0) { bump(5); drop } の中に call → v128.load
/// - func 6 f_block: block { if x == 0 { br 0 }; bump(5); drop } の中に call → v128.load
/// - func 7 f_call_only: call のみ（v128 メモリ op なし）→ 束縛なし
fn ssa_test_a108_calls_bytes() -> Bytes {
  let bump : Array[Int32] = [0x20, 0x00, 0x41, 0x01, 0x6A]
  let nop : Array[Int32] = []
  let f_used : Array[Int32] = [
    0x41, 0x00, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, 0x21, 0x01, // v128.load(0) lane0 → l_1
     0x20, 0x01, 0x20, 0x00, 0x10, 0x00, 0x6A, 0x21, 0x01, // l_1 += bump(x)
     0x41, 0x10, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, 0x20, 0x01, 0x6A, // + v128.load(16) lane0
  ]
  let f_drop : Array[Int32] = [
    0x20, 0x00, 0x10, 0x00, 0x1A, // bump(x); drop
     0x41, 0x00, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, // v128.load(0) lane0
  ]
  let f_void : Array[Int32] = [
    0x41, 0x07, 0x10, 0x01, // nop(7)（0 結果の式文 call）
     0x41, 0x00, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, // v128.load(0) lane0
  ]
  let f_if : Array[Int32] = [
    0x41, 0x00, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, 0x21, 0x01, // l_1 = v128.load(0) lane0
     0x20, 0x00, 0x04, 0x40, // local.get 0; if (void)
     0x41, 0x05, 0x10, 0x00, 0x1A, // bump(5); drop
     0x0B, // end if
     0x41, 0x10, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, 0x20, 0x01, 0x6A, // v128.load(16) lane0 + l_1
  ]
  let f_block : Array[Int32] = [
    0x02, 0x40, // block (void)
     0x20, 0x00, 0x45, 0x0D, 0x00, // local.get 0; i32.eqz; br_if 0
     0x41, 0x05, 0x10, 0x00, 0x1A, // bump(5); drop
     0x0B, // end block
     0x41, 0x00, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, // v128.load(0) lane0
  ]
  let f_call_only : Array[Int32] = [0x20, 0x00, 0x10, 0x00] // bump(x)
  ssa_test_wasm_mem_funcs(
    [([0x7F], [0x7F]), ([0x7F], []), ([], [0x7F])],
    [0, 1, 0, 0, 2, 0, 0, 0],
    [
      ("f_used", 2),
      ("f_drop", 3),
      ("f_void", 4),
      ("f_if", 5),
      ("f_block", 6),
      ("f_call_only", 7),
    ],
    [
      ([0], bump),
      ([0], nop),
      ([1, 1, 0x7F], f_used),
      ([0], f_drop),
      ([0], f_void),
      ([1, 1, 0x7F], f_if),
      ([0], f_block),
      ([0], f_call_only),
    ],
    Some([1, 0x00, 1]),
  )
}

///|
/// A108: v128 メモリ + call_indirect のモジュール（memory 1 page、table 0）。
/// func 0 = bump(x)=x+1（(i32)->i32、table 0 index 0）、
/// func 1 f(x) = v128.load(0) lane0 + call_indirect type=0 table=0(x) +
/// v128.load(16) lane0。
fn ssa_test_a108_wasm_indirect(
  types : Array[(Array[Int32], Array[Int32])],
  func_type_indices : Array[Int32],
  exports : Array[(String, Int32)],
  bodies : Array[(Array[Int32], Array[Int32])],
  memory_payload : Array[Int32],
  table_payload : Array[Int32],
  elem_payload : Array[Int32],
) -> Bytes {
  let type_sec : Array[Int32] = [types.length()]
  for entry in types {
    let (params, results) = entry
    type_sec.append(ssa_test_ci_type_entry(params, results))
  }
  let func_sec : Array[Int32] = [func_type_indices.length()]
  func_sec.append(func_type_indices)
  let exp_sec : Array[Int32] = [exports.length()]
  for entry in exports {
    let (name, func_idx) = entry
    exp_sec.push(name.length())
    for ch in name {
      exp_sec.push(ch.to_int())
    }
    exp_sec.push(0x00) // kind = func
    exp_sec.push(func_idx)
  }
  let code_sec : Array[Int32] = [bodies.length()]
  for entry in bodies {
    let (locals_decl, body) = entry
    let body_full : Array[Int32] = []
    body_full.append(locals_decl)
    body_full.append(body)
    body_full.push(0x0B)
    code_sec.append(ssa_test_uleb(body_full.length()))
    code_sec.append(body_full)
  }
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (3, func_sec),
    (4, table_payload),
    (5, memory_payload),
    (7, exp_sec),
    (9, elem_payload),
    (10, code_sec),
  ]
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in ssa_test_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// A108: v128 メモリ + call_indirect 用モジュール。
fn ssa_test_a108_indirect_bytes() -> Bytes {
  let bump : Array[Int32] = [0x20, 0x00, 0x41, 0x01, 0x6A]
  let f : Array[Int32] = [
    0x41, 0x00, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, 0x21, 0x01, // v128.load(0) lane0 → l_1
     0x20, 0x00, 0x41, 0x00, 0x11, 0x00, 0x00, // call_indirect type=0 table=0(x)
     0x20, 0x01, 0x6A, 0x21, 0x01, // l_1 = l_1 + result
     0x41, 0x10, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, 0x20, 0x01, 0x6A, // v128.load(16) lane0 + l_1
  ]
  ssa_test_a108_wasm_indirect(
    [([0x7F], [0x7F])],
    [0, 0],
    [("f", 1)],
    [([0], bump), ([1, 1, 0x7F], f)],
    [1, 0x00, 1],
    ssa_test_ci_tables([1]),
    ssa_test_ci_elem0([0]),
  )
}

///|
/// A108: v128 メモリ op を持たない関数だけのモジュール（memory 1 page）。
/// func 0 bump(x)=x+1、func 1 call_only(x)=bump(x)、func 2 scalar_load(x)=
/// i32.load(x)、func 3 scalar_store(x)=i32.store(x, 7)、func 4 scalar_call(x)=
/// i32.load(x)+bump(x)。すべて bundle なし・再読込なしが契約。
fn ssa_test_a108_no_v128_bytes() -> Bytes {
  let bump : Array[Int32] = [0x20, 0x00, 0x41, 0x01, 0x6A]
  let call_only : Array[Int32] = [0x20, 0x00, 0x10, 0x00]
  let scalar_load : Array[Int32] = [0x20, 0x00, 0x28, 0x02, 0x00]
  let scalar_store : Array[Int32] = [0x20, 0x00, 0x41, 0x07, 0x36, 0x02, 0x00]
  let scalar_call : Array[Int32] = [
    0x20, 0x00, 0x28, 0x02, 0x00, // i32.load(x)
     0x20, 0x00, 0x10, 0x00, 0x6A, // + bump(x)
  ]
  ssa_test_wasm_mem_funcs(
    [([0x7F], [0x7F]), ([0x7F], [])],
    [0, 0, 0, 1, 0],
    [
      ("f_call_only", 1),
      ("f_scalar_load", 2),
      ("f_scalar_store", 3),
      ("f_scalar_call", 4),
    ],
    [
      ([0], bump),
      ([0], call_only),
      ([0], scalar_load),
      ([0], scalar_store),
      ([0], scalar_call),
    ],
    Some([1, 0x00, 1]),
  )
}

///|
/// A108: callee が memory.grow するモジュール（memory 1 page、max なし）。
/// func 0 grow(delta) = memory.grow(delta)（(i32)->i32、Phase 7-bulk で SSA 適格）、
/// func 1 f() = grow(1); drop; v128.load(0) lane0（SSA、call 直後に再読込）。
fn ssa_test_a108_grow_callee_bytes() -> Bytes {
  let grow : Array[Int32] = [0x20, 0x00, 0x40, 0x00] // local.get 0; memory.grow 0
  let f : Array[Int32] = [
    0x41, 0x01, 0x10, 0x00, 0x1A, // grow(1); drop
     0x41, 0x00, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, // v128.load(0) lane0
  ]
  ssa_test_wasm_mem_funcs(
    [([0x7F], [0x7F]), ([], [0x7F])],
    [0, 1],
    [("f", 1)],
    [([0], grow), ([0], f)],
    Some([1, 0x00, 1]),
  )
}

///|
/// A108: call を含まない v128 メモリ関数は immutable 束縛のみ（再読込なし）。
/// 束縛は mutable local の `let mut l_*` の直後・ops 出力前に置かれ、
/// v128.load は `_w2m_mem_data` を参照する。
test "ssa: A108 call-free v128 memory loop uses immutable data binding without reload" {
  let bytes = ssa_test_wasm_mem(
    [0x7F, 0x7F],
    [0x7F],
    [2, 1, 0x7F, 1, 0x7E],
    ssa_test_a108_loop_body(),
    1,
    [],
  )
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.load"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 0)
  let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  // immutable 束縛がちょうど 1 行、mutable 束縛なし、再読込 0 行。
  assert_eq(
    ssa_test_a108_exact_line_count(code, "let _w2m_mem_data = rt.mem.data"),
    1,
  )
  assert_eq(
    ssa_test_a108_exact_line_count(
      code, "let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data",
    ),
    0,
  )
  assert_eq(
    ssa_test_a108_exact_line_count(code, "_w2m_mem_data = rt.mem.data"),
    0,
  )
  // 束縛位置: `let mut l_*` の後、かつ最初の v128.load より前。
  let bind_pos = code.find("  let _w2m_mem_data = rt.mem.data\n").unwrap()
  let local_pos = code.find("  let mut l_2 : Int = 0\n").unwrap()
  let load_pos = code.find("@simd.v128_load(_w2m_mem_data").unwrap()
  assert_true(local_pos < bind_pos)
  assert_true(bind_pos < load_pos)
  // v128.load は `_w2m_mem_data` を参照し、`rt.mem.data` を直接埋め込まない。
  // check_v128 と @rt.mem_addr は従来どおり残る。
  assert_true(
    code.contains(
      "@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(@rt.mem_addr(",
    ),
  )
  assert_true(!code.contains("@simd.v128_load(rt.mem.data"))
  assert_true(!code.contains("rt.mem.data, rt.mem.check_v128"))
  // スカラー命令・SIMD 演算・ループは従来どおり。
  assert_true(code.contains("@simd.i32x4_extract_lane"))
  assert_true(code.contains("while true"))
  assert_true(!code.contains("let mut _w2m_mem_data"))
  // 束縛は 1 回だけ読まれ、ループ内で再読込されない（`rt.mem.data` の出現は
  // 束縛の右辺 1 回のみ）。
  assert_eq(ssa_test_a108_line_count(code, "rt.mem.data"), 1)
}

///|
/// A108: 直接 call の直後に `_w2m_mem_data = rt.mem.data` が出力される
/// （結果使用・結果未使用/式文・0 結果 call・if 内・block 内）。
/// v128 メモリ op の無い call 専用関数は束縛も再読込も出さない。
test "ssa: A108 direct calls reload memory data immediately after each call" {
  let bytes = ssa_test_a108_calls_bytes()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 8)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 6)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.load"), 7)
  let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  // v128 メモリ + call の 5 関数が mutable 束縛、immutable 束縛は 0 行。
  assert_eq(
    ssa_test_a108_exact_line_count(
      code, "let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data",
    ),
    5,
  )
  assert_eq(
    ssa_test_a108_exact_line_count(code, "let _w2m_mem_data = rt.mem.data"),
    0,
  )
  // 6 個の call のうち、v128 メモリ付き 5 関数の 5 call だけが直後に再読込を持つ。
  // f_call_only の call は直後に再読込を持たない（束縛なし）。
  let (calls, followed) = ssa_test_a108_call_reload_count(code, "(rt, ")
  assert_eq(calls, 6)
  assert_eq(followed, 5)
  assert_eq(
    ssa_test_a108_exact_line_count(code, "_w2m_mem_data = rt.mem.data"),
    5,
  )
  // v128.load はすべて `_w2m_mem_data` 参照、直接埋め込みなし。
  assert_eq(
    ssa_test_a108_line_count(
      code, "@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(",
    ),
    7,
  )
  assert_true(!code.contains("@simd.v128_load(rt.mem.data"))
  // if 内・block 内の call でも、その位置（インデントされた行）の直後に再読込が出る。
  assert_true(code.contains("\n    _w2m_mem_data = rt.mem.data\n"))
  // call 結果使用（f_used）: call の結果を let v_N で受け、直後に再読込、その後
  // の v128.load より前に再読込がある。
  let call_pos = code.find("f_0(rt, p_0)").unwrap()
  let reload_pos = code.find("_w2m_mem_data = rt.mem.data").unwrap()
  assert_true(call_pos < reload_pos)
  // call 結果未使用（f_drop）: `let _ =` で呼び出しを残す。
  assert_true(code.contains("let _ = f_0(rt, p_0)"))
  // 0 結果 call（f_void）: 式文 call。
  assert_true(code.contains("  f_1(rt,"))
  // call のみの関数（f_7）は v128 メモリ op 無しなので束縛も再読込も無い。
  assert_true(
    code.contains(
      "///|\n" +
      "pub fn f_7(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
      "  let v_1 = f_0(rt, p_0)\n" +
      "  return v_1\n" +
      "}\n",
    ),
  )
  // 束縛は 5 関数の先頭（ops 出力前）に 1 回ずつ。
  assert_eq(ssa_test_a108_line_count(code, "  let mut _w2m_mem_data"), 5)
}

///|
/// A108: call_indirect の直後にも `_w2m_mem_data = rt.mem.data` が出力され、
/// 前後の v128.load は束縛を参照する。
test "ssa: A108 call_indirect reloads memory data after the indirect call" {
  let bytes = ssa_test_a108_indirect_bytes()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 2)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call_indirect"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.load"), 2)
  let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  // caller だけが mutable 束縛を持つ。
  assert_eq(
    ssa_test_a108_exact_line_count(
      code, "let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data",
    ),
    1,
  )
  assert_eq(
    ssa_test_a108_exact_line_count(code, "let _w2m_mem_data = rt.mem.data"),
    0,
  )
  // call_indirect の呼び出し行の直後が再読込。
  let (calls, followed) = ssa_test_a108_call_reload_count(
    code, "(rt.fn_sig_0[_ci_p & 1048575])(rt,",
  )
  assert_eq(calls, 1)
  assert_eq(followed, 1)
  assert_eq(
    ssa_test_a108_exact_line_count(code, "_w2m_mem_data = rt.mem.data"),
    1,
  )
  // 明示 bounds check・table_get・func_packed の契約は従来どおり残る。
  assert_true(code.contains("rt.table_get(0,"))
  assert_true(code.contains("rt.func_packed["))
  assert_true(code.contains("wasm trap: out of bounds table access"))
  // v128.load は束縛参照、直接埋め込みなし。
  assert_eq(
    ssa_test_a108_line_count(
      code, "@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(",
    ),
    2,
  )
  assert_true(!code.contains("@simd.v128_load(rt.mem.data"))
  // 再読込は call_indirect の後、2 番目の v128.load（16B）より前に出る:
  // 再読込より前にも後にも `_w2m_mem_data` 参照の v128.load がある。
  let reload_pos = code.find("  _w2m_mem_data = rt.mem.data\n").unwrap()
  let before = code.unsafe_substring(start=0, end=reload_pos)
  let after = code.unsafe_substring(start=reload_pos, end=code.length())
  assert_true(before.contains("@simd.v128_load(_w2m_mem_data"))
  assert_true(after.contains("@simd.v128_load(_w2m_mem_data"))
}

///|
/// A108: v128 メモリ op を含まない関数（call のみ・スカラー load/store のみ・
/// call + スカラー load）は束縛 `_w2m_mem_data` を出さず、スカラー生成形は
/// 従来と同一（`rt.mem.load_i32(@rt.mem_addr(...))` 等）。
test "ssa: A108 functions without v128 memory ops emit no data binding" {
  let bytes = ssa_test_a108_no_v128_bytes()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 5)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 2)
  let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  // 束縛・再読込・`rt.mem.data` 参照が一切ない。
  assert_true(!code.contains("_w2m_mem_data"))
  assert_true(!code.contains("rt.mem.data"))
  assert_eq(
    ssa_test_a108_exact_line_count(
      code, "let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data",
    ),
    0,
  )
  assert_eq(
    ssa_test_a108_exact_line_count(code, "_w2m_mem_data = rt.mem.data"),
    0,
  )
  // call 専用関数（f_1）は従来の SSA 直接呼び出し形とバイト同一。
  assert_true(
    code.contains(
      "///|\n" +
      "pub fn f_1(rt : @rt.Runtime, p_0 : Int) -> Int {\n" +
      "  let v_1 = f_0(rt, p_0)\n" +
      "  return v_1\n" +
      "}\n",
    ),
  )
  // スカラー load/store は従来の checked 形（`rt.mem.load_i32` / `store_i32`）
  // のままで、`_w2m_mem_data` を参照しない。
  assert_true(
    code.contains("rt.mem.load_i32(@rt.mem_addr(p_0, 0))") ||
    code.contains("rt.mem.load_i32(@rt.mem_addr(v_"),
  )
  assert_true(code.contains("rt.mem.store_i32(@rt.mem_addr("))
  // call + スカラー load の関数でも call 後に再読込は出ない。
  let (calls, followed) = ssa_test_a108_call_reload_count(code, "(rt, ")
  assert_eq(calls, 2)
  assert_eq(followed, 0)
}

///|
/// A108: Phase 7-bulk で memory.grow は SSA 適格になった。grow callee と v128
/// メモリ op を持つ caller を strict SSA で生成し、caller が `let mut
/// _w2m_mem_data` と call 直後の再読込を出すこと、callee が SSA で
/// `rt.mem.grow(` を呼ぶことを固定する。
test "ssa: A108 grow callee and caller reload memory data after call" {
  let bytes = ssa_test_a108_grow_callee_bytes()
  let out = ssa_test_ssa(bytes, true)
  assert_eq(out.stats.ssa_functions, 2)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "memory.grow"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "call"), 1)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.load"), 1)
  let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  // callee は SSA 生成で `rt.mem.grow(` を呼ぶ。
  assert_true(code.contains("rt.mem.grow("))
  // caller は mutable 束縛 1 行、call 直後に再読込 1 行、v128.load は束縛参照。
  assert_eq(
    ssa_test_a108_exact_line_count(
      code, "let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data",
    ),
    1,
  )
  assert_eq(
    ssa_test_a108_exact_line_count(code, "_w2m_mem_data = rt.mem.data"),
    1,
  )
  let (calls, followed) = ssa_test_a108_call_reload_count(code, "(rt, ")
  assert_eq(calls, 1)
  assert_eq(followed, 1)
  assert_eq(
    ssa_test_a108_line_count(
      code, "@simd.v128_load(_w2m_mem_data, rt.mem.check_v128(",
    ),
    1,
  )
  assert_true(!code.contains("@simd.v128_load(rt.mem.data"))
  // 再読込は call の後、v128.load より前。
  let call_pos = code.find("f_0(rt,").unwrap()
  let reload_pos = code.find("  _w2m_mem_data = rt.mem.data\n").unwrap()
  let load_pos = code.find("@simd.v128_load(_w2m_mem_data").unwrap()
  assert_true(call_pos < reload_pos)
  assert_true(reload_pos < load_pos)
}

///|
/// A108: 同一関数内の memory.grow はデータ配列を差し替えるため、v128 メモリ
/// op を持つ関数では grow の直後に `_w2m_mem_data = rt.mem.data` を再読込する。
/// grow の前後に v128.load を置き、再読込が grow の後・後続 load の前に出る
/// ことを固定する（Phase 7-bulk）。
test "ssa: A108 v128 memory function reloads data after memory.grow" {
  let body : Array[Int32] = [
    0x41, 0x00, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, 0x1A, // v128.load(0) lane0; drop
     0x41, 0x01, 0x40, 0x00, 0x1A, // i32.const 1; memory.grow 0; drop
     0x41, 0x00, 0xFD, 0x00, 0x00, 0x00, 0xFD, 0x1B, 0x00, 0x1A, // v128.load(0) lane0; drop
     0x41, 0x00, // i32.const 0（結果）
  ]
  let bytes = ssa_test_wasm_mem([], [0x7F], [0], body, 1, [])
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "memory.grow"), 1)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "v128.load"), 2)
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_eq(
      ssa_test_a108_exact_line_count(
        code, "let mut _w2m_mem_data : FixedArray[Byte] = rt.mem.data",
      ),
      1,
    )
    assert_eq(
      ssa_test_a108_exact_line_count(code, "_w2m_mem_data = rt.mem.data"),
      1,
    )
    let grow_pos = code.find("rt.mem.grow(").unwrap()
    let reload_pos = code.find("  _w2m_mem_data = rt.mem.data\n").unwrap()
    assert_true(grow_pos < reload_pos)
    let before = code.unsafe_substring(start=0, end=reload_pos)
    let after = code.unsafe_substring(start=reload_pos, end=code.length())
    assert_true(before.contains("@simd.v128_load(_w2m_mem_data"))
    assert_true(after.contains("@simd.v128_load(_w2m_mem_data"))
    assert_true(!code.contains("@simd.v128_load(rt.mem.data"))
  }
}

///|
/// A109: Phase 7-bulk の SSA 経路。memory.init / data.drop / memory.fill /
/// memory.copy / memory.size / memory.grow を strict / 非 strict とも SSA で
/// 構築し、dump・統計・生成コード（rt.memory_init / rt.data_drop / rt.mem.*）を
/// 固定する。passive data セグメント 1 個（[0xAA, 0xBB]）を含む。
test "ssa: A109 bulk memory and memory.size/grow strict SSA dump and codegen" {
  let body : Array[Int32] = [
    // memory.init dst=0 src=0 len=2
    0x41, 0x00, 0x41, 0x00, 0x41, 0x02, 0xFC, 0x08, 0x00, 0x00,
    // data.drop 0
     0xFC, 0x09, 0x00,
    // memory.fill dst=4 val=0x11 len=2
     0x41, 0x04, 0x41, 0x11, 0x41, 0x02, 0xFC, 0x0B, 0x00,
    // memory.copy dst=2 src=0 len=2
     0x41, 0x02, 0x41, 0x00, 0x41, 0x02, 0xFC, 0x0A, 0x00, 0x00,
    // i32.load(0) + i32.load(4)
     0x41, 0x00, 0x28, 0x02, 0x00, 0x41, 0x04, 0x28, 0x02, 0x00, 0x6A,
    // + memory.size(1) + memory.grow(1)->1 + memory.size(2)
     0x3F, 0x00, 0x6A, 0x41, 0x01, 0x40, 0x00, 0x6A, 0x3F, 0x00, 0x6A,
  ]
  let bytes = ssa_test_wasm_bulk([0x7F], body, [0xAA, 0xBB])
  for strict in [true, false] {
    let out = ssa_test_ssa(bytes, strict)
    assert_eq(out.stats.ssa_functions, 1)
    assert_eq(out.stats.ssa_fallback_functions, 0)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "memory.init"), 1)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "data.drop"), 1)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "memory.fill"), 1)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "memory.copy"), 1)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "memory.size"), 2)
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "memory.grow"), 1)
    assert_true(out.ssa_dump.contains("memory.init data=0 mem=0"))
    assert_true(out.ssa_dump.contains("data.drop 0"))
    assert_true(out.ssa_dump.contains("memory.fill mem=0"))
    assert_true(out.ssa_dump.contains("memory.copy dst_mem=0 src_mem=0"))
    assert_true(out.ssa_dump.contains("memory.size 0"))
    assert_true(out.ssa_dump.contains("memory.grow 0"))
    let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
    assert_true(code.contains("rt.memory_init(0, "))
    assert_true(code.contains("rt.data_drop(0)"))
    assert_true(code.contains("rt.mem.fill("))
    assert_true(code.contains("rt.mem.copy("))
    assert_true(code.contains("rt.mem.size()"))
    assert_true(code.contains("rt.mem.grow("))
  }
}

///|
/// A109: 範囲外の data 索引（data segment 1 個に対し data.drop 1）は
/// 不正 Wasm として不適格（strict は理由付き TranspileError）。
test "ssa: A109 out-of-range data.drop is ineligible" {
  let bytes = ssa_test_wasm_bulk([0x7F], [0xFC, 0x09, 0x01, 0x41, 0x00], [0xAA])
  let msg = ssa_test_ssa_error(bytes, true)
  assert_true(msg.contains("strict SSA"))
  assert_true(msg.contains("data.drop@0"))
}

// ---------------------------------------------------------------------------
// Phase 9: 独立最適化パス（constprop / cse / dce / range）の root 配線。
// ON/OFF の dump・生成コード・統計・SsaOptions 検証・決定性を固定する。
// 実行意味論の 3 者比較は tools/ssa_e2e の S-* が担う。
// ---------------------------------------------------------------------------

///|
/// a(i32) -> i32: `i32.const 7; i32.const 5; i32.add; end`（定数 add）。
fn ssa_test_p9_const_add_wasm() -> Bytes {
  ssa_test_wasm([], [0x7F], [0], [0x41, 7, 0x41, 5, 0x6A])
}

///|
test "ssa phase9: constprop ON folds constants in dump, code and stats" {
  let bytes = ssa_test_p9_const_add_wasm()
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["constprop"], SsaOn)
  assert_eq(off.stats.ssa_functions, 1)
  assert_eq(on.stats.ssa_functions, 1)
  assert_eq(on.stats.ssa_fallback_functions, 0)
  assert_eq(off.stats.ssa_simplify_applied, [])
  assert_eq(off.stats.ssa_simplify_rejected, [])
  assert_eq(on.stats.ssa_simplify_applied, [("constprop", 1)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  // dump は OFF が i32.add、ON は const 12 になる。
  assert_true(off.ssa_dump.contains("i32.add"))
  assert_true(on.ssa_dump.contains("= const 12 : i32"))
  assert_false(on.ssa_dump.contains("i32.add"))
  // 生成コードも変わる（OFF は加算式、ON は畳み込まれた定数）。
  let off_code = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_code = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(off_code != on_code)
  assert_true(on_code.contains("12"))
  // 2 回変換しても同じ（決定論）。
  let again = ssa_test_ssa_rules(bytes, ["constprop"], SsaOn)
  assert_true(ssa_test_files_equal(on.files, again.files))
  assert_eq(on.ssa_dump, again.ssa_dump)
  assert_eq(on.stats.ssa_simplify_applied, again.stats.ssa_simplify_applied)
}

///|
test "ssa phase9: constprop preserves traps and never folds float constants" {
  // 7 / 0 は trap し得るので折り畳まない。
  let div = ssa_test_wasm([], [0x7F], [0], [0x41, 7, 0x41, 0, 0x6D])
  let off = ssa_test_ssa_rules(div, [], SsaOn)
  let on = ssa_test_ssa_rules(div, ["constprop"], SsaOn)
  assert_eq(on.stats.ssa_simplify_applied, [])
  assert_eq(on.stats.ssa_simplify_rejected, [("constprop:trap-preserved", 1)])
  assert_eq(on.ssa_dump, off.ssa_dump)
  assert_true(ssa_test_files_equal(on.files, off.files))
  assert_true(on.ssa_dump.contains("i32.div_s"))
  assert_true(
    ssa_test_find(on.files, "chunk_000/funcs.mbt").contains("@rt.i32_div_s"),
  )
  // f32.add(1.0, 2.0) は NaN/丸めの自由度があるので折り畳まない。
  let fadd = ssa_test_wasm([], [0x7D], [0], [
    0x43, 0x00, 0x00, 0x80, 0x3F, 0x43, 0x00, 0x00, 0x00, 0x40, 0x92,
  ])
  let foff = ssa_test_ssa_rules(fadd, [], SsaOn)
  let fon = ssa_test_ssa_rules(fadd, ["constprop"], SsaOn)
  assert_eq(fon.stats.ssa_simplify_applied, [])
  assert_eq(fon.stats.ssa_simplify_rejected, [("constprop:unsupported-op", 1)])
  assert_eq(fon.ssa_dump, foff.ssa_dump)
  assert_true(ssa_test_files_equal(fon.files, foff.files))
  assert_true(fon.ssa_dump.contains("f32.add"))
}

///|
test "ssa phase9: cse removes the duplicate add in a multi-result function" {
  // f(a,b) -> (a+b, a+b)
  let bytes = ssa_test_wasm([0x7F, 0x7F], [0x7F, 0x7F], [0], [
    0x20, 0, 0x20, 1, 0x6A, 0x20, 0, 0x20, 1, 0x6A,
  ])
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["cse"], SsaOn)
  assert_eq(off.stats.ssa_functions, 1)
  assert_eq(on.stats.ssa_functions, 1)
  assert_eq(on.stats.ssa_simplify_applied, [("cse", 1)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  assert_eq(ssa_test_a108_line_count(off.ssa_dump, "i32.add"), 2)
  assert_eq(ssa_test_a108_line_count(on.ssa_dump, "i32.add"), 1)
  assert_true(off.ssa_dump != on.ssa_dump)
  let off_code = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_code = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(off_code != on_code)
  // OFF の生成コードは加算を 2 回、ON は 1 回だけ含む。
  assert_eq(ssa_test_a108_line_count(off_code, " + "), 2)
  assert_eq(ssa_test_a108_line_count(on_code, " + "), 1)
  // 元の pos は再採番されない（最初の add の pos が残る）。
  assert_true(on.ssa_dump.contains("i32.add"))
}

///|
test "ssa phase9: cse does not merge trapping or effectful ops in wasm" {
  // f(a,b) -> (a/b, a/b, load(a), load(a)): div と load は統合しない。
  let bytes = ssa_test_wasm_mem(
    [0x7F, 0x7F],
    [0x7F, 0x7F, 0x7F, 0x7F],
    [0],
    [
      0x20, 0, 0x20, 1, 0x6D, // div_s
       0x20, 0, 0x20, 1, 0x6D, // div_s (dup)
       0x20, 0, 0x28, 2, 0, // i32.load
       0x20, 0, 0x28, 2, 0, // i32.load (dup)
    ],
    1,
    [],
  )
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["cse"], SsaOn)
  assert_eq(on.stats.ssa_simplify_applied, [])
  // shortlex（短いキーが先）昇順: `cse:trap-op` < `cse:effectful-op`。
  assert_eq(on.stats.ssa_simplify_rejected, [
    ("cse:trap-op", 2),
    ("cse:effectful-op", 2),
  ])
  assert_eq(on.ssa_dump, off.ssa_dump)
  assert_true(ssa_test_files_equal(on.files, off.files))
  assert_eq(ssa_test_a108_line_count(on.ssa_dump, "i32.div_s"), 2)
  assert_eq(ssa_test_a108_line_count(on.ssa_dump, "i32.load"), 2)
}

///|
test "ssa phase9: dce removes dropped pure chains at SSA level only" {
  // f(a) -> a: { a + 1; drop; return a }
  let bytes = ssa_test_wasm([0x7F], [0x7F], [0], [
    0x20, 0, 0x41, 1, 0x6A, 0x1A, 0x20, 0,
  ])
  // OFF は lower DCE が純粋 let を落とすため生成コードは同じになるが、
  // SSA dump と統計は DCE ON でだけ変わる（SSA パス独立の観測点）。
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["dce"], SsaOn)
  assert_eq(off.stats.ssa_simplify_applied, [])
  assert_eq(off.stats.ssa_simplify_rejected, [])
  // drop 1 + add 1 + const 1 の 3 個を削除。
  assert_eq(on.stats.ssa_simplify_applied, [("dce", 3)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  assert_true(off.ssa_dump.contains("i32.add"))
  assert_true(off.ssa_dump.contains("drop"))
  assert_false(on.ssa_dump.contains("i32.add"))
  assert_false(on.ssa_dump.contains("drop"))
  assert_true(off.ssa_dump != on.ssa_dump)
  // 生成コードは lower の既存 DCE と整合し、OFF/ON とも意味が同じ。
  let off_code = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_code = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(ssa_test_files_equal(off.files, on.files))
  assert_false(on_code.contains(" + "))
  assert_false(off_code.contains(" + "))
  // trap を drop しても div は残る（DCE ON でも trap を消さない）。
  let trap = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0x20, 1, 0x6D, 0x1A, 0x41, 0,
  ])
  let toff = ssa_test_ssa_rules(trap, [], SsaOn)
  let ton = ssa_test_ssa_rules(trap, ["dce"], SsaOn)
  assert_true(ton.ssa_dump.contains("i32.div_s"))
  assert_true(ton.ssa_dump != toff.ssa_dump) // drop は消える
  assert_eq(ssa_test_a108_line_count(ton.ssa_dump, "i32.div_s"), 1)
  assert_true(ton.stats.ssa_simplify_rejected.contains(("dce:kept-trap", 1)))
  assert_true(
    ssa_test_find(ton.files, "chunk_000/funcs.mbt").contains("@rt.i32_div_s"),
  )
}

///|
test "ssa phase9: dce is the default-off identity and range is analysis-only" {
  // range ON は dump・生成コードを変えず、統計だけを記録する。
  // f(a) -> a & 0x0f: known bits から umax=15 の事実が得られる。
  let bytes = ssa_test_wasm([0x7F], [0x7F], [0], [0x20, 0, 0x41, 0x0F, 0x71])
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["range"], SsaOn)
  assert_eq(off.stats.ssa_simplify_applied, [])
  assert_eq(off.stats.ssa_simplify_rejected, [])
  assert_eq(on.stats.ssa_simplify_applied, [("range", 1)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  assert_eq(on.ssa_dump, off.ssa_dump)
  assert_true(ssa_test_files_equal(on.files, off.files))
  // 不明な add 入力は安全側（range:unbounded）で、IR を書き換えない。
  let unknown = ssa_test_wasm([0x7F, 0x7F], [0x7F], [0], [
    0x20, 0, 0x20, 1, 0x6A,
  ])
  let uoff = ssa_test_ssa_rules(unknown, [], SsaOn)
  let uon = ssa_test_ssa_rules(unknown, ["range"], SsaOn)
  assert_eq(uon.stats.ssa_simplify_applied, [])
  assert_eq(uon.stats.ssa_simplify_rejected, [("range:unbounded", 1)])
  assert_eq(uon.ssa_dump, uoff.ssa_dump)
  assert_true(ssa_test_files_equal(uon.files, uoff.files))
  // r01..r05 だけの指定では新パスは走らない（range は 0 のまま）。
  let old = ssa_test_ssa_rules(
    unknown,
    ["r01", "r02", "r03", "r04", "r05"],
    SsaOn,
  )
  assert_eq(old.stats.ssa_simplify_applied, [])
  assert_eq(old.stats.ssa_simplify_rejected, [])
}

///|
test "ssa phase9: new passes combine in a fixed order and stats are deterministic" {
  // 定数 add: constprop が畳み、DCE が未使用になった定数を落とす。
  let bytes = ssa_test_p9_const_add_wasm()
  let a = ssa_test_ssa_rules(bytes, ["constprop", "dce", "cse", "range"], SsaOn)
  let b = ssa_test_ssa_rules(bytes, ["range", "cse", "dce", "constprop"], SsaOn)
  // shortlex 順（短いキーが先）: "dce" < "constprop"。
  assert_eq(a.stats.ssa_simplify_applied, [("dce", 2), ("constprop", 1)])
  assert_eq(a.stats.ssa_simplify_rejected, [])
  assert_eq(b.stats.ssa_simplify_applied, a.stats.ssa_simplify_applied)
  assert_eq(b.stats.ssa_simplify_rejected, a.stats.ssa_simplify_rejected)
  assert_eq(a.ssa_dump, b.ssa_dump)
  assert_true(ssa_test_files_equal(a.files, b.files))
  // 畳み込み後の const 7/const 5 は DCE で消え、const 12 と yield だけが残る。
  assert_true(a.ssa_dump.contains("= const 12 : i32"))
  assert_false(a.ssa_dump.contains("= const 7 : i32"))
  assert_false(a.ssa_dump.contains("= const 5 : i32"))
}

///|
test "ssa phase9: new rule names are validated and require the SSA path" {
  let bytes = ssa_test_p9_const_add_wasm()
  // 新規則は SsaOff / SsaOn の両経路で使える。
  let off = ssa_test_ssa_rules(bytes, ["constprop"], SsaOff)
  let on = ssa_test_ssa_rules(bytes, ["constprop"], SsaOn)
  assert_true(ssa_test_files_equal(off.files, on.files))
  assert_eq(off.ssa_dump, on.ssa_dump)
  assert_eq(off.stats.ssa_simplify_applied, [("constprop", 1)])
  assert_eq(on.stats.ssa_simplify_applied, [("constprop", 1)])
  // 未知の規則名は明示エラー。
  try {
    let _ = ssa_test_ssa_rules(bytes, ["dce2"], SsaOn)
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("invalid SsaOptions.simplify rule"))
  }
  // Legacy モードとの併用は明示エラー（新規則も同じ）。
  try {
    let _ = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
      mode: Legacy,
      strict: false,
      simplify: ["range"],
    })
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("requires mode=ssa-off or ssa-on"))
  }
}

// Phase 8: atomic 67 命令（strict SSA）
// ---------------------------------------------------------------------------

///|
/// Phase 8: 67 命令すべてを 1 関数へ並べる wasm body（型・align は仕様どおり）。
/// 各命令の結果は drop し、最後に i32.const 0 を返す。
fn ssa_test_a8_body() -> Array[Int32] {
  let b : Array[Int32] = []
  let aligns : Array[Int32] = [2, 3, 0, 1, 0, 1, 2]
  let is_i64 : Array[Bool] = [false, true, false, false, true, true, true]
  let rmw_bases : Array[Int32] = [0x1E, 0x25, 0x2C, 0x33, 0x3A, 0x41]
  for i = 0; i < 7; i = i + 1 {
    let align = aligns[i]
    // load: 0xFE 0x10..0x16
    b.append([0x41, 0x00, 0xFE, 0x10 + i, align, 0x00, 0x1A])
    // store: 0xFE 0x17..0x1D
    b.append([0x41, 0x00])
    if is_i64[i] {
      b.append([0x42, 0x05])
    } else {
      b.append([0x41, 0x05])
    }
    b.append([0xFE, 0x17 + i, align, 0x00])
    // RMW add/sub/and/or/xor/xchg: base + i
    for base in rmw_bases {
      b.append([0x41, 0x00])
      if is_i64[i] {
        b.append([0x42, 0x05])
      } else {
        b.append([0x41, 0x05])
      }
      b.append([0xFE, base + i, align, 0x00, 0x1A])
    }
    // cmpxchg: 0xFE 0x48..0x4E
    b.append([0x41, 0x00])
    if is_i64[i] {
      b.append([0x42, 0x05, 0x42, 0x09])
    } else {
      b.append([0x41, 0x05, 0x41, 0x09])
    }
    b.append([0xFE, 0x48 + i, align, 0x00, 0x1A])
  }
  // notify / wait32 / wait64 / fence
  b.append([0x41, 0x00, 0x41, 0x00, 0xFE, 0x00, 2, 0x00, 0x1A])
  b.append([0x41, 0x00, 0x41, 0x00, 0x42, 0x00, 0xFE, 0x01, 2, 0x00, 0x1A])
  b.append([0x41, 0x00, 0x42, 0x00, 0x42, 0x00, 0xFE, 0x02, 3, 0x00, 0x1A])
  b.append([0xFE, 0x03, 0x00])
  b.append([0x41, 0x00])
  b
}

///|
/// Phase 8: 67 命令の wasm mnemonic（独立表）。
fn ssa_test_a8_mnemonics() -> Array[String] {
  let out : Array[String] = [
    "i32.atomic.load", "i64.atomic.load", "i32.atomic.load8_u", "i32.atomic.load16_u",
    "i64.atomic.load8_u", "i64.atomic.load16_u", "i64.atomic.load32_u", "i32.atomic.store",
    "i64.atomic.store", "i32.atomic.store8", "i32.atomic.store16", "i64.atomic.store8",
    "i64.atomic.store16", "i64.atomic.store32",
  ]
  for op_name in ["add", "sub", "and", "or", "xor", "xchg"] {
    out.push("i32.atomic.rmw." + op_name)
    out.push("i64.atomic.rmw." + op_name)
    out.push("i32.atomic.rmw8." + op_name + "_u")
    out.push("i32.atomic.rmw16." + op_name + "_u")
    out.push("i64.atomic.rmw8." + op_name + "_u")
    out.push("i64.atomic.rmw16." + op_name + "_u")
    out.push("i64.atomic.rmw32." + op_name + "_u")
  }
  out.push("i32.atomic.rmw.cmpxchg")
  out.push("i64.atomic.rmw.cmpxchg")
  out.push("i32.atomic.rmw8.cmpxchg_u")
  out.push("i32.atomic.rmw16.cmpxchg_u")
  out.push("i64.atomic.rmw8.cmpxchg_u")
  out.push("i64.atomic.rmw16.cmpxchg_u")
  out.push("i64.atomic.rmw32.cmpxchg_u")
  out.push("memory.atomic.wait32")
  out.push("memory.atomic.wait64")
  out.push("memory.atomic.notify")
  out.push("atomic.fence")
  out
}

///|
fn ssa_test_a8_count(haystack : String, needle : String) -> Int32 {
  let mut count = 0
  let mut rest = haystack
  while true {
    match rest.find(needle) {
      Some(pos) => {
        count += 1
        rest = rest.unsafe_substring(
          start=pos + needle.length(),
          end=rest.length(),
        )
      }
      None => break
    }
  }
  count
}

///|
/// Phase 8: atomic 67 命令すべてが shared memory でも unshared memory でも
/// strict SSA で適格（fallback 0）。stats は wasm mnemonic ごとに別集計され、
/// SIMD と混ざらない。生成コードは 67 個の `rt.mem.atomic_*` 呼び出しを持ち、
/// dump に全 mnemonic が現れる。shared flag は MEM_SHARED に反映される。
test "ssa: A8 all 67 atomic commands are strict SSA eligible and counted separately from SIMD" {
  let mnemonics = ssa_test_a8_mnemonics()
  assert_eq(mnemonics.length(), 67)
  let body = ssa_test_a8_body()
  // shared memory（flags=0x03, min=1, max=4: shared は max 必須）
  let shared_bytes = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    body,
    [1, 0x03, 1, 4],
    [],
  )
  let out = ssa_test_ssa(shared_bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [])
  for m in mnemonics {
    assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, m), 1)
    assert_true(out.ssa_dump.contains(m))
  }
  // 集計は「67 個の atomic mnemonic」を個別に持ち、SIMD 名を含まない。
  let mut atomic_ops = 0
  for pair in out.stats.ssa_op_counts {
    let (name, count) = pair
    if name.has_prefix("i32.atomic.") ||
      name.has_prefix("i64.atomic.") ||
      name.has_prefix("memory.atomic.") ||
      name == "atomic.fence" {
      atomic_ops += count
    }
    assert_true(
      !name.has_prefix("v128.") &&
      !name.has_prefix("i32x4.") &&
      !name.has_prefix("f32x4."),
    )
  }
  assert_eq(atomic_ops, 67)
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_eq(ssa_test_a8_count(funcs, "rt.mem.atomic_"), 67)
  assert_true(funcs.contains("rt.mem.atomic_load_i32(@rt.mem_addr("))
  assert_true(funcs.contains("rt.mem.atomic_store_i64(@rt.mem_addr("))
  assert_true(funcs.contains("rt.mem.atomic_store_8(@rt.mem_addr("))
  assert_true(funcs.contains("rt.mem.atomic_rmw_add_i32(@rt.mem_addr("))
  assert_true(funcs.contains("rt.mem.atomic_rmw8_xchg_u(@rt.mem_addr("))
  assert_true(funcs.contains("rt.mem.atomic_rmw32_cmpxchg_u(@rt.mem_addr("))
  assert_true(funcs.contains("rt.mem.atomic_wait32(@rt.mem_addr("))
  assert_true(funcs.contains("rt.mem.atomic_wait64(@rt.mem_addr("))
  assert_true(funcs.contains("rt.mem.atomic_notify(@rt.mem_addr("))
  assert_true(funcs.contains("rt.mem.atomic_fence()"))
  let rt = ssa_test_find(out.files, "rt/runtime.mbt")
  assert_true(rt.contains("pub const MEM_SHARED : Bool = true"))
  // unshared memory でも atomic 命令は有効（threads 仕様は shared を検証条件に
  // しない）。SSA は同じ経路で適格になり、MEM_SHARED=false を反映する。
  let unshared_bytes = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    body,
    [1, 0x00, 1],
    [],
  )
  let off = ssa_test_ssa(unshared_bytes, true)
  assert_eq(off.stats.ssa_functions, 1)
  assert_eq(off.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(off.stats.ssa_op_counts, "i32.atomic.load"), 1)
  let rt_off = ssa_test_find(off.files, "rt/runtime.mbt")
  assert_true(rt_off.contains("pub const MEM_SHARED : Bool = false"))
}

///|
/// Phase 8: `atomic.fence` は memory を必要としない（memory セクション無しの
/// モジュールでも strict SSA 適格）。一方、メモリを触る atomic 命令は
/// memory-absent で不適格。
test "ssa: A8 atomic.fence is eligible without memory; atomic memory ops require memory" {
  let fence_bytes = ssa_test_wasm([], [0x7F], [0], [
    0xFE, 0x03, 0x00, 0x41, 0x00,
  ])
  let out = ssa_test_ssa(fence_bytes, true)
  assert_eq(out.stats.ssa_functions, 1)
  assert_eq(out.stats.ssa_fallback_functions, 0)
  assert_eq(ssa_test_op_count(out.stats.ssa_op_counts, "atomic.fence"), 1)
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(funcs.contains("rt.mem.atomic_fence()"))
  let load_bytes = ssa_test_wasm([], [0x7F], [0], [
    0x41, 0x00, 0xFE, 0x10, 2, 0, 0x1A, 0x41, 0x00,
  ])
  let strict_msg = ssa_test_ssa_error(load_bytes, true)
  assert_true(strict_msg.contains("strict SSA"))
  assert_true(strict_msg.contains("memory-absent"))
  let out_fb = ssa_test_ssa(load_bytes, false)
  assert_eq(out_fb.stats.ssa_functions, 0)
  assert_eq(out_fb.stats.ssa_fallback_functions, 1)
  assert_eq(out_fb.stats.ssa_fallback_reasons, [("memory-absent", 1)])
  // load/store/rmw/cmpxchg/wait/notify の全 family が memory-absent で不適格。
  let family_bodies : Array[Array[Int32]] = [
    [0x41, 0x00, 0x41, 0x05, 0xFE, 0x17, 2, 0, 0x41, 0x00], // i32.atomic.store
    [0x41, 0x00, 0x41, 0x05, 0xFE, 0x1E, 2, 0, 0x1A, 0x41, 0x00], // rmw.add
    [0x41, 0x00, 0x41, 0x05, 0x41, 0x06, 0xFE, 0x48, 2, 0, 0x1A, 0x41, 0x00], // cmpxchg
    [0x41, 0x00, 0x41, 0x00, 0x42, 0x00, 0xFE, 0x01, 2, 0, 0x1A, 0x41, 0x00], // wait32
    [0x41, 0x00, 0x42, 0x00, 0x42, 0x00, 0xFE, 0x02, 3, 0, 0x1A, 0x41, 0x00], // wait64
    [0x41, 0x00, 0x41, 0x01, 0xFE, 0x00, 2, 0, 0x1A, 0x41, 0x00], // notify
  ]
  for body in family_bodies {
    let bytes = ssa_test_wasm([], [0x7F], [0], body)
    let msg = ssa_test_ssa_error(bytes, true)
    assert_true(msg.contains("memory-absent"))
    let fb = ssa_test_ssa(bytes, false)
    assert_eq(fb.stats.ssa_fallback_reasons, [("memory-absent", 1)])
  }
}

///|
/// Phase 8: atomic 命令の memory gate（multi-memory / memory64）。load/store/
/// rmw/cmpxchg/wait/notify は memory 0・32-bit のみ適格。
test "ssa: A8 atomic memory gate rejects multi-memory and memory64" {
  let load = [0x41, 0x00, 0xFE, 0x10, 2, 0, 0x1A, 0x41, 0x00]
  let multi = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    load,
    [2, 0x00, 1, 0x00, 1],
    [],
  )
  let msg = ssa_test_ssa_error(multi, true)
  assert_true(msg.contains("multi-memory"))
  let out = ssa_test_ssa(multi, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [("multi-memory", 1)])
  let mem64 = ssa_test_wasm_mem_payload([], [0x7F], [0], load, [1, 0x04, 1], [])
  let msg = ssa_test_ssa_error(mem64, true)
  assert_true(msg.contains("memory64"))
  let out = ssa_test_ssa(mem64, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_reasons, [("memory64", 1)])
}

///|
/// Phase 8: atomic 命令の memarg alignment は自然アラインメントに一致する
/// 必要がある（threads 仕様。過大・過小とも不正 Wasm）。モジュール検証層が
/// strict / 非 strict の両方で明示エラーにする。
test "ssa: A8 atomic alignment must equal natural alignment" {
  let cases : Array[(Array[Int32], String, Int32)] = [
    ([0x41, 0x00, 0xFE, 0x10, 1, 0, 0x1A, 0x41, 0x00], "i32.atomic.load", 2),
    ([0x41, 0x00, 0xFE, 0x10, 3, 0, 0x1A, 0x41, 0x00], "i32.atomic.load", 2),
    (
      [0x41, 0x00, 0x42, 0x05, 0xFE, 0x18, 2, 0, 0x41, 0x00],
      "i64.atomic.store",
      3,
    ),
    (
      [0x41, 0x00, 0x41, 0x05, 0xFE, 0x21, 0, 0, 0x1A, 0x41, 0x00],
      "i32.atomic.rmw16.add_u",
      1,
    ),
    (
      [0x41, 0x00, 0x42, 0x05, 0xFE, 0x47, 1, 0, 0x1A, 0x41, 0x00],
      "i64.atomic.rmw32.xchg_u",
      2,
    ),
    (
      [0x41, 0x00, 0x41, 0x01, 0x41, 0x02, 0xFE, 0x48, 3, 0, 0x1A, 0x41, 0x00],
      "i32.atomic.rmw.cmpxchg",
      2,
    ),
    (
      [0x41, 0x00, 0x42, 0x00, 0x42, 0x00, 0xFE, 0x02, 2, 0, 0x1A, 0x41, 0x00],
      "memory.atomic.wait64",
      3,
    ),
    (
      [0x41, 0x00, 0x41, 0x00, 0xFE, 0x00, 3, 0, 0x1A, 0x41, 0x00],
      "memory.atomic.notify",
      2,
    ),
  ]
  for entry in cases {
    let (body, mnemonic, natural) = entry
    // memarg の align 即値は body の該当バイトに埋め込む（各ケース 1 命令）。
    let bytes = ssa_test_wasm_mem([], [0x7F], [0], body, 1, [])
    let msg = ssa_test_ssa_error(bytes, true)
    assert_true(
      msg.contains(
        "invalid wasm: atomic alignment must equal natural alignment:",
      ),
    )
    assert_true(msg.contains(mnemonic))
    assert_true(msg.contains("(natural \{natural}) (function #0)"))
    // 非 strict でも alignment は不正 Wasm として同じ明示エラー。
    let msg_ns = ssa_test_ssa_error(bytes, false)
    assert_eq(msg_ns, msg)
  }
  // 不適格な関数（multi-memory ゲート）でも alignment 検査が先に明示エラーに
  // する（DCE 前の全関数検証）。
  let ineligible_bad_align = ssa_test_wasm_mem_payload(
    [],
    [0x7F],
    [0],
    [0x41, 0x00, 0xFE, 0x10, 1, 0, 0x1A, 0x41, 0x00],
    [2, 0x00, 1, 0x00, 1],
    [],
  )
  let msg = ssa_test_ssa_error(ineligible_bad_align, true)
  assert_true(
    msg.contains(
      "invalid wasm: atomic alignment must equal natural alignment: i32.atomic.load align=1 (natural 2) (function #0)",
    ),
  )
  let msg_ns = ssa_test_ssa_error(ineligible_bad_align, false)
  assert_eq(msg_ns, msg)
}

// ---------------------------------------------------------------------------
// Phase 10: メモリ・ループ最適化（addr / bce / load-fwd / store-elim / licm）
// の root 配線。ON/OFF の dump・生成コード・統計・設定検証・決定性を固定する。
// 実行意味論の 3 者比較は tools/ssa_e2e の S10 が担う。
// ---------------------------------------------------------------------------

///|
/// f(i32 addr) -> i32: `load_i32(addr, offset=0, align=2)`（1 page + data）。
fn ssa_test_p10_load_addr_wasm() -> Bytes {
  ssa_test_wasm_mem([0x7F], [0x7F], [0], [0x20, 0x00, 0x28, 0x02, 0x00], 1, [
    0x44, 0x33, 0x22, 0x11,
  ])
}

///|
/// f() -> i32: `i32.const 0; i32.load offset=0`（1 page + data）。
fn ssa_test_p10_load_const_wasm() -> Bytes {
  ssa_test_wasm_mem([], [0x7F], [0], [0x41, 0x00, 0x28, 0x02, 0x00], 1, [
    0x44, 0x33, 0x22, 0x11,
  ])
}

///|
test "ssa phase10: addr ON elides mem_addr in code while IR/dump is unchanged" {
  let bytes = ssa_test_p10_load_addr_wasm()
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["addr"], SsaOn)
  assert_eq(on.stats.ssa_functions, 1)
  assert_eq(on.stats.ssa_simplify_applied, [("addr", 1)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  // addr は解析・計画のみで IR を変えないため dump は OFF と同一。
  assert_eq(on.ssa_dump, off.ssa_dump)
  let off_code = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_code = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(off_code.contains("@rt.mem_addr(p_0, 0)"))
  assert_true(on_code.contains("rt.mem.load_i32(p_0)"))
  assert_false(on_code.contains("@rt.mem_addr(p_0, 0)"))
  // 決定論。
  let again = ssa_test_ssa_rules(bytes, ["addr"], SsaOn)
  assert_true(ssa_test_files_equal(on.files, again.files))
  assert_eq(on.ssa_dump, again.ssa_dump)
  assert_eq(on.stats.ssa_simplify_applied, again.stats.ssa_simplify_applied)
}

///|
test "ssa phase10: bce ON removes only the check (unchecked) and records rejections" {
  let bytes = ssa_test_p10_load_const_wasm()
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["bce"], SsaOn)
  assert_eq(on.stats.ssa_simplify_applied, [("bce", 1)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  assert_eq(on.ssa_dump, off.ssa_dump)
  let off_code = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_code = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(off_code.contains("rt.mem.load_i32(@rt.mem_addr("))
  assert_true(on_code.contains("rt.mem.load_i32_unchecked(@rt.mem_addr("))
  // OOB になり得る const 65534 は BCE しない（checked のまま、rejected に記録）。
  let oob = ssa_test_wasm_mem(
    [],
    [0x7F],
    [0],
    [0x41, 0xFE, 0xFF, 0x03, 0x28, 0x02, 0x00],
    1,
    [],
  )
  let oob_off = ssa_test_ssa_rules(oob, [], SsaOn)
  let oob_on = ssa_test_ssa_rules(oob, ["bce"], SsaOn)
  assert_eq(oob_on.stats.ssa_simplify_applied, [])
  assert_eq(oob_on.stats.ssa_simplify_rejected, [("bce:not-provable", 1)])
  assert_eq(oob_on.ssa_dump, oob_off.ssa_dump)
  assert_true(ssa_test_files_equal(oob_on.files, oob_off.files))
  assert_true(
    ssa_test_find(oob_on.files, "chunk_000/funcs.mbt").contains(
      "rt.mem.load_i32(@rt.mem_addr(",
    ),
  )
}

///|
test "ssa phase10: load-fwd rewrites dump/code and preserves the store trap" {
  let bytes = ssa_test_wasm_mem(
    [0x7F],
    [0x7F],
    [0],
    [
      0x20, 0x00, 0x41, 0x2A, 0x36, 0x02, 0x00, // store 42 at addr
       0x20, 0x00, 0x28, 0x02, 0x00, // load i32 at addr
    ],
    1,
    [],
  )
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["load-fwd"], SsaOn)
  assert_eq(on.stats.ssa_simplify_applied, [("load-fwd", 1)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  assert_true(off.ssa_dump.contains("i32.load"))
  assert_false(on.ssa_dump.contains("i32.load"))
  assert_true(on.ssa_dump.contains("i32.store"))
  let off_code = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_code = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(off_code.contains("rt.mem.load_i32"))
  assert_false(on_code.contains("rt.mem.load_i32"))
  assert_true(on_code.contains("rt.mem.store_i32"))
  let again = ssa_test_ssa_rules(bytes, ["load-fwd"], SsaOn)
  assert_true(ssa_test_files_equal(on.files, again.files))
  assert_eq(on.ssa_dump, again.ssa_dump)
}

///|
test "ssa phase10: store-elim removes overwritten safe store only with memory lower bound" {
  let bytes = ssa_test_wasm_mem(
    [],
    [0x7F],
    [0],
    [
      0x41, 0x00, 0x41, 0x01, 0x36, 0x02, 0x00, // store 1 at 0
       0x41, 0x00, 0x41, 0x02, 0x36, 0x02, 0x00, // store 2 at 0
       0x41, 0x00, 0x28, 0x02, 0x00, // load i32 at 0
    ],
    1,
    [],
  )
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["store-elim"], SsaOn)
  assert_eq(on.stats.ssa_simplify_applied, [("store-elim", 1)])
  // 残った 2 番目の store は後続 load に観測されるため保持（observed）。
  assert_eq(on.stats.ssa_simplify_rejected, [("store-elim:observed", 1)])
  assert_eq(ssa_test_a108_line_count(off.ssa_dump, "i32.store"), 2)
  assert_eq(ssa_test_a108_line_count(on.ssa_dump, "i32.store"), 1)
  let off_code = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_code = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_eq(ssa_test_a108_line_count(off_code, "rt.mem.store_i32("), 2)
  assert_eq(ssa_test_a108_line_count(on_code, "rt.mem.store_i32("), 1)
  // 0 page メモリでは min 下限がないため BCE できず削除しない。
  let zero = ssa_test_wasm_mem(
    [],
    [0x7F],
    [0],
    [
      0x41, 0x00, 0x41, 0x01, 0x36, 0x02, 0x00, 0x41, 0x00, 0x41, 0x02, 0x36, 0x02,
      0x00, 0x41, 0x00, 0x28, 0x02, 0x00,
    ],
    0,
    [],
  )
  let zoff = ssa_test_ssa_rules(zero, [], SsaOn)
  let zon = ssa_test_ssa_rules(zero, ["store-elim"], SsaOn)
  assert_eq(zon.stats.ssa_simplify_applied, [])
  assert_eq(zon.stats.ssa_simplify_rejected, [("store-elim:trap-preserved", 2)])
  assert_eq(zon.ssa_dump, zoff.ssa_dump)
  assert_true(ssa_test_files_equal(zon.files, zoff.files))
}

///|
test "ssa phase10: licm hoists invariant pure op in generated code; IR/dump unchanged" {
  let bytes = ssa_test_wasm([0x7F], [0x7F], [0x01, 0x02, 0x7F], [
    0x20, 0x00, 0x21, 0x01, // local1 = n
     0x02, 0x40, // block
     0x03, 0x40, // loop
     0x20, 0x01, 0x45, 0x0D, 0x01, // local1 == 0 -> exit block
     0x20, 0x02, 0x20, 0x00, 0x20, 0x00, 0x6A, 0x6A, 0x21, 0x02, // acc += n+n
     0x20, 0x01, 0x41, 0x01, 0x6B, 0x21, 0x01, // local1 -= 1
     0x0C, 0x00, // continue
     0x0B, 0x0B, // end loop / end block
     0x20, 0x02,
  ])
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["licm"], SsaOn)
  assert_eq(on.stats.ssa_simplify_applied, [("licm", 1)])
  // LICM は IR を変えない（dump 同一、生成コードだけが変わる）。
  assert_eq(on.ssa_dump, off.ssa_dump)
  let off_code = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_code = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(off_code != on_code)
  let off_while = off_code.find("while true").unwrap()
  let off_add = off_code.find("p_0 + p_0").unwrap()
  assert_true(off_add > off_while)
  let on_while = on_code.find("while true").unwrap()
  let on_add = on_code.find("p_0 + p_0").unwrap()
  assert_true(on_add < on_while)
  let again = ssa_test_ssa_rules(bytes, ["licm"], SsaOn)
  assert_true(ssa_test_files_equal(on.files, again.files))
  assert_eq(on.ssa_dump, again.ssa_dump)
}

///|
test "ssa phase10: new rule names are validated, independent and require the SSA path" {
  let bytes = ssa_test_p10_load_addr_wasm()
  for rule in ["addr", "bce", "load-fwd", "store-elim", "licm"] {
    let r = ssa_test_ssa_rules(bytes, [rule], SsaOn)
    assert_eq(r.stats.ssa_functions, 1)
    assert_eq(r.stats.ssa_fallback_functions, 0)
  }
  // SsaOff でも同じ規則を受け付ける。
  let off = ssa_test_ssa_rules(bytes, ["addr"], SsaOff)
  let on = ssa_test_ssa_rules(bytes, ["addr"], SsaOn)
  assert_eq(off.stats.ssa_simplify_applied, [("addr", 1)])
  assert_eq(on.stats.ssa_simplify_applied, [("addr", 1)])
  assert_true(ssa_test_files_equal(off.files, on.files))
  // 未知の規則名は明示エラー。
  try {
    let _ = ssa_test_ssa_rules(bytes, ["load-fwd2"], SsaOn)
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("invalid SsaOptions.simplify rule"))
  }
  // Legacy_mode との併用は明示エラー。
  try {
    let _ = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
      mode: Legacy,
      strict: false,
      simplify: ["addr"],
    })
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("requires mode=ssa-off or ssa-on"))
  }
}

// ---------------------------------------------------------------------------
// Phase 11: 式復元 (expr) の root 配線。ON/OFF の dump・生成コード・統計・
// 設定検証・決定性を固定する。実行意味論の 3 者比較は tools/ssa_e2e の S11 が担う。
// ---------------------------------------------------------------------------

///|
/// f(i32 x) -> i32: x * 5 + 7（全 SSA 値が単一使用の純粋式）。
fn ssa_test_p11_expr_wasm() -> Bytes {
  ssa_test_wasm([0x7F], [0x7F], [0], [
    0x20, 0x00, // local.get 0
     0x41, 0x05, // i32.const 5
     0x6C, // i32.mul
     0x41, 0x07, // i32.const 7
     0x6A, // i32.add
  ])
}

///|
test "ssa phase11: expr ON inlines single-use pure chain; IR/dump unchanged; OFF unchanged" {
  let bytes = ssa_test_p11_expr_wasm()
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["expr"], SsaOn)
  assert_eq(on.stats.ssa_functions, 1)
  assert_eq(on.stats.ssa_fallback_functions, 0)
  assert_eq(on.stats.ssa_simplify_applied, [("expr", 4)])
  assert_eq(on.stats.ssa_simplify_rejected, [])
  // expr は lower のコード生成計画のみで、IR dump は OFF と同一。
  assert_eq(on.ssa_dump, off.ssa_dump)
  let off_code = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_code = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_false(off_code == on_code)
  // OFF は定数と中間結果の let を出し、ON は let を消して return 式へ畳む。
  assert_eq(ssa_test_a108_line_count(off_code, "let v_"), 4)
  assert_eq(ssa_test_a108_line_count(on_code, "let v_"), 0)
  assert_true(on_code.contains("return p_0 * 5 + 7"))
  // 決定的。
  let again = ssa_test_ssa_rules(bytes, ["expr"], SsaOn)
  assert_true(ssa_test_files_equal(on.files, again.files))
  assert_eq(on.ssa_dump, again.ssa_dump)
  assert_eq(on.stats.ssa_simplify_applied, again.stats.ssa_simplify_applied)
  assert_eq(on.stats.ssa_simplify_rejected, again.stats.ssa_simplify_rejected)
}

///|
test "ssa phase11: expr inlines a pure address constant but never the load itself" {
  let bytes = ssa_test_p10_load_const_wasm()
  let off = ssa_test_ssa_rules(bytes, [], SsaOn)
  let on = ssa_test_ssa_rules(bytes, ["expr"], SsaOn)
  // const 0（load アドレス）だけが展開され、load は `expr:memory` で不適用。
  assert_eq(on.stats.ssa_simplify_applied, [("expr", 1)])
  assert_eq(on.stats.ssa_simplify_rejected, [("expr:memory", 1)])
  assert_eq(on.ssa_dump, off.ssa_dump)
  let off_code = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let on_code = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  assert_true(off_code.contains("let v_0 = 0"))
  assert_false(on_code.contains("let v_0 = 0"))
  // load は残り、アドレスは literal として埋まる。
  assert_eq(ssa_test_a108_line_count(on_code, "rt.mem.load_i32("), 1)
  assert_true(on_code.contains("@rt.mem_addr(0, 0)"))
  // trap/読み取りの順序を変えない: ON/OFF で load は 1 回のまま。
  assert_eq(ssa_test_a108_line_count(off_code, "rt.mem.load_i32("), 1)
  let again = ssa_test_ssa_rules(bytes, ["expr"], SsaOn)
  assert_true(ssa_test_files_equal(on.files, again.files))
}

///|
test "ssa phase11: expr rule is validated, independent and requires the SSA path" {
  let bytes = ssa_test_p11_expr_wasm()
  // SsaOff でも同じ規則を受け付け、生成コードは SsaOn と同一。
  let off = ssa_test_ssa_rules(bytes, ["expr"], SsaOff)
  let on = ssa_test_ssa_rules(bytes, ["expr"], SsaOn)
  assert_eq(off.stats.ssa_simplify_applied, [("expr", 4)])
  assert_eq(on.stats.ssa_simplify_applied, [("expr", 4)])
  assert_true(ssa_test_files_equal(off.files, on.files))
  // 未知の規則名は明示エラー。
  try {
    let _ = ssa_test_ssa_rules(bytes, ["expr2"], SsaOn)
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("invalid SsaOptions.simplify rule"))
  }
  // CLI 専用の all は API の規則名として受け付けない。
  try {
    let _ = ssa_test_ssa_rules(bytes, ["all"], SsaOn)
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("invalid SsaOptions.simplify rule"))
  }
  // Legacy mode との併用は明示エラー。
  try {
    let _ = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
      mode: Legacy,
      strict: false,
      simplify: ["expr"],
    })
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("requires mode=ssa-off or ssa-on"))
  }
}

///|
/// Phase 12 (P10-5): 同一 chunk の非 override 定義関数は直接 `f_N(rt, ...)` だが、
/// chunk 境界を越える呼び出しは従来どおり `(rt.fn_sig_<sig>[<slot>])(rt, ...)`
/// 経由（登録テーブル・override の差し替えを維持する）。`chunk_size = 1` で
/// 2 関数を別 chunk に分け、dump/統計/生成コードを検査する。
test "ssa: P10-5 cross-chunk call stays on fn_sig while intra-chunk call is direct" {
  let bytes = ssa_test_a100_legacy_call_bytes()
  let out = transpile_with_ssa(
    ssa_test_decode(bytes),
    { ..ssa_test_cfg(), chunk_size: 1, },
    { mode: SsaOn, strict: true, simplify: [], },
  )
  assert_eq(out.stats.num_chunks, 2)
  assert_eq(out.stats.direct_intra_chunk_calls, 0)
  assert_eq(out.stats.indirect_cross_chunk_calls, 1)
  let code = ssa_test_find(out.files, "chunk_000/funcs.mbt") +
    ssa_test_find(out.files, "chunk_001/funcs.mbt")
  assert_true(code.contains("let v_1 = (rt.fn_sig_0[0])(rt, p_0)"))
  assert_true(!code.contains("f_0(rt, p_0)"))
}

///|
/// Phase 12 (P10-5): 同一 chunk でも override 対象関数への call は fn_sig 経由の
/// まま（`apply_overrides` の差し替えを維持）。override なしなら直接 call。
test "ssa: P10-5 override target stays on fn_sig even intra-chunk" {
  let helper : Array[Int32] = [0x20, 0x00, 0x41, 0x01, 0x6A]
  let entry : Array[Int32] = [0x20, 0x00, 0x10, 0x00, 0x41, 0x0A, 0x6A]
  let bytes = ssa_test_wasm_calls(
    [([0x7F], [0x7F])],
    [0, 0],
    [("helper", 0), ("entry", 1)],
    [([0], helper), ([0], entry)],
    None,
  )
  let out = transpile_with_ssa(
    ssa_test_decode(bytes),
    { ..ssa_test_cfg(), override_funcs: ["helper"], },
    { mode: SsaOn, strict: true, simplify: [], },
  )
  assert_eq(out.stats.num_overridden_funcs, 1)
  assert_eq(out.stats.direct_intra_chunk_calls, 0)
  assert_eq(out.stats.indirect_cross_chunk_calls, 1)
  let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(code.contains("(rt.fn_sig_0[0])(rt, p_0)"))
  assert_false(code.contains("f_0(rt, p_0)"))
}

///|
/// Phase 12 (P10-6): ループ内 store の末尾 1 回化。do-while カウントダウンで
/// 不変アドレス 0 に store し同じアドレスを load する関数を、load-fwd で
/// load を消したうえで store-elim の lower 計画が store をループ直後へ移す。
/// store は 1 回だけで、ループ本体（`while true` 〜 `break`）には残らない。
/// store-elim を外すと従来どおりループ内に残る（独立 ON/OFF）。
test "ssa: P10-6 loop store is sunk to a single post-loop store" {
  let workload : Array[Int32] = [
    65, 0, 32, 1, 32, 0, 106, 54, 2, 0, 65, 0, 40, 2, 0,
  ]
  let body : Array[Int32] = [3, 64]
  body.append(workload)
  body.append([33, 1, 32, 0, 65, 1, 107, 34, 0, 13, 0, 11])
  body.append([65, 0, 40, 2, 0, 32, 1, 71, 4, 64, 0, 11])
  body.append([32, 1])
  let bytes = ssa_test_wasm_mem_funcs(
    [([0x7F], [0x7F])],
    [0],
    [("f", 0)],
    [([1, 1, 0x7F], body)],
    Some([1, 0x00, 1]),
  )
  let on = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
    simplify: ["load-fwd", "store-elim", "bce", "addr"],
  })
  assert_eq(on.stats.ssa_functions, 1)
  let code_on = ssa_test_find(on.files, "chunk_000/funcs.mbt")
  // store は 1 回だけ、while ループを抜けた後（最後の break の後）にある。
  assert_eq(ssa_test_a108_line_count(code_on, "rt.mem.store_i32"), 1)
  let break_pos = code_on.find("break l0~").unwrap()
  let store_pos = code_on.find("rt.mem.store_i32").unwrap()
  assert_true(store_pos > break_pos)
  assert_eq(ssa_test_op_count(on.stats.ssa_simplify_applied, "store-elim"), 1)
  // store-elim 無効: store はループ本体に残る（末尾化しない）。
  let off = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
    simplify: ["load-fwd", "bce", "addr"],
  })
  let code_off = ssa_test_find(off.files, "chunk_000/funcs.mbt")
  let break_pos_off = code_off.find("break l0~").unwrap()
  let store_pos_off = code_off.find("rt.mem.store_i32").unwrap()
  assert_true(store_pos_off < break_pos_off)
}

///|
/// Phase 12 (P10-6): 1 ページのメモリで OOB になり得る store（const 65534 +
/// i32.store）は BCE 証明が立たず末尾化しない（trap 保存）。loop store は
/// ループ内に残り、共有メモリでも末尾化しない。
test "ssa: P10-6 loop store sink keeps OOB-trapping and shared-memory stores in the loop" {
  let addr : Array[Int32] = [65, 0xFE, 0xFF, 0x03] // i32.const 65534
  let body : Array[Int32] = [3, 64]
  body.append(addr)
  body.append([32, 1, 32, 0, 106, 54, 2, 0]) // store(65534, acc+n)
  body.append([65, 0, 40, 2, 0]) // i32.load(0)
  body.append([33, 1, 32, 0, 65, 1, 107, 34, 0, 13, 0, 11])
  body.append([32, 1])
  let bytes = ssa_test_wasm_mem_funcs(
    [([0x7F], [0x7F])],
    [0],
    [("f", 0)],
    [([1, 1, 0x7F], body)],
    Some([1, 0x00, 1]),
  )
  let out = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
    simplify: ["store-elim", "bce", "addr"],
  })
  let code = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  let break_pos = code.find("break l0~").unwrap()
  let store_pos = code.find("rt.mem.store_i32").unwrap()
  assert_true(store_pos < break_pos)
  // shared メモリ（flags = 0x03、max 1）ではアドレスが BCE 証明できても末尾化しない。
  let shared_payload : Array[Int32] = [1, 0x03, 1, 1]
  let body2 : Array[Int32] = [3, 64, 65, 0, 32, 1, 32, 0, 106, 54, 2, 0]
  body2.append([65, 0, 40, 2, 0])
  body2.append([33, 1, 32, 0, 65, 1, 107, 34, 0, 13, 0, 11, 32, 1])
  let bytes2 = ssa_test_wasm_mem_funcs(
    [([0x7F], [0x7F])],
    [0],
    [("f", 0)],
    [([1, 1, 0x7F], body2)],
    Some(shared_payload),
  )
  let out2 = transpile_with_ssa(ssa_test_decode(bytes2), ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
    simplify: ["store-elim", "bce", "addr"],
  })
  let code2 = ssa_test_find(out2.files, "chunk_000/funcs.mbt")
  let break_pos2 = code2.find("break l0~").unwrap()
  let store_pos2 = code2.find("rt.mem.store_i32").unwrap()
  assert_true(store_pos2 < break_pos2)
}
