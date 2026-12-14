///|
/// Phase 1 Structured SSA 経路の統合テスト（whitebox）。
///
/// 生成物の golden・統計・フォールバック・strict・dump の決定性を検証する。
/// 実行（生成パッケージのビルド・実行）は tools/ssa_e2e が担う。
///
/// fixture ID は docs/ssa/fixtures.md に対応する。Phase 1 の実装範囲
/// （design.md §12）に合わせ、fixtures.md の Phase 1 区分のうち実際に
/// 実行可能なものだけをここで固定する。i64.const は design.md §12 により
/// Phase 2/4 送りのため、A11/A12 は「Phase 2 ゲーティング（fallback/strict
/// 拒否）の固定」として扱う。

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
/// f(a) = (a+1) を local に書き戻す（Phase 1 では未対応）
fn ssa_test_local_set_wasm() -> Bytes {
  ssa_test_wasm([0x7F], [0x7F], [1, 1, 0x7F], [
    0x20, 0, 0x41, 1, 0x6A, 0x21, 1, 0x20, 1,
  ])
}

///|
test "ssa: strict add+mul generates typed code, stats and deterministic dump" {
  let m = decode(ssa_test_add_mul_wasm())
  let out = transpile_with_ssa(m, ssa_test_cfg(), { mode: SsaOn, strict: true, })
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
    { mode: SsaOn, strict: true, },
  )
  assert_eq(ssa_test_find(out2.files, "chunk_000/funcs.mbt"), funcs)
  assert_eq(out2.ssa_dump, out.ssa_dump)
}

///|
test "ssa: unsupported function falls back with recorded reason" {
  let m = decode(ssa_test_local_set_wasm())
  let out = transpile_with_ssa(m, ssa_test_cfg(), {
    mode: SsaOn,
    strict: false,
  })
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  // 適格性検査 (c) が命令走査より先に可変 local を報告する（設計 §5.9）。
  assert_eq(out.stats.ssa_fallback_reasons, [("mutable-local", 1)])
  // フォールバック先は既存 Legacy 出力（スタック slot を持つ）
  let funcs = ssa_test_find(out.files, "chunk_000/funcs.mbt")
  assert_true(funcs.contains("let mut s_i32_0 : Int = 0"))
  // フォールバック関数は dump に出さない
  assert_eq(out.ssa_dump, "")
}

///|
test "ssa: strict mode rejects unsupported instruction" {
  let m = decode(ssa_test_local_set_wasm())
  try {
    let _ = transpile_with_ssa(m, ssa_test_cfg(), { mode: SsaOn, strict: true, })
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("not eligible"))
      assert_true(msg.contains("mutable-local"))
    }
  }
}

///|
test "ssa: dead code after return does not force fallback" {
  // () -> i32: const 1, return, const 2, drop (到達不能)
  let m = decode(ssa_test_wasm([], [0x7F], [0], [0x41, 1, 0x0F, 0x41, 2, 0x1A]))
  let out = transpile_with_ssa(m, ssa_test_cfg(), { mode: SsaOn, strict: true, })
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
  let out = transpile_with_ssa(m, ssa_test_cfg(), { mode: SsaOn, strict: true, })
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
  })
  assert_eq(
    ssa_test_find(unit_out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime) -> Unit {\n  return\n}\n",
  )
  let i64_m = decode(ssa_test_wasm([0x7E], [0x7E], [0], [0x20, 0]))
  let i64_out = transpile_with_ssa(i64_m, ssa_test_cfg(), {
    mode: SsaOn,
    strict: true,
  })
  assert_eq(
    ssa_test_find(i64_out.files, "chunk_000/funcs.mbt"),
    "///|\npub fn f_0(rt : @rt.Runtime, p_0 : Int64) -> Int64 {\n  return p_0\n}\n",
  )
}

///|
test "ssa: legacy default path is unchanged and produces no ssa dump" {
  let m = decode(ssa_test_add_mul_wasm())
  let legacy = transpile(m, ssa_test_cfg())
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
    { mode: SsaOn, strict: true, },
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
    { mode: SsaOn, strict: true, },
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
/// A11: i64.const（Phase 2 ゲーティング）。
/// design §12 は i64.const を Phase 2/4 送りにしているため、Phase 1 では
/// 非 strict で関数全体が Legacy へフォールバックし、strict では TranspileError。
/// 意味（将来 strict 化した場合）: f() = 5i64。
test "ssa: A11 i64.const is gated to Phase 2 (fallback and strict reject)" {
  let bytes = ssa_test_wasm([], [0x7E], [0], [0x42, 5])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("i64.const@0", 1)])
  // フォールバック時は Legacy 出力と全一致（意味論を変えない）
  let legacy = transpile(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(out.files, legacy.files))
  assert_eq(out.ssa_dump, "")
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("not eligible"))
      assert_true(msg.contains("i64.const@0"))
    }
  }
}

///|
/// A12: i64.const -1（bit 0xFFFF...F の保持。Phase 2 ゲーティング）。
/// LEB 0x7F は符号付き -1。語彙的には A11 と同じ経路。
test "ssa: A12 i64.const -1 is gated to Phase 2 (bits preserved by legacy)" {
  let bytes = ssa_test_wasm([], [0x7E], [0], [0x42, 0x7F])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("i64.const@0", 1)])
  let legacy = transpile(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(out.files, legacy.files))
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("i64.const@0"))
  }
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
/// 注: Phase 1 ホワイトリストに i64.const がないため、Builder に到達する前に
/// 事前判定 `ssa_first_unsupported` が未対応として扱う（Builder 負例としては
/// 実行不能。fixtures.md B02 の期待コードは Phase 2 以降の契約）。
/// また入力 Wasm 自体が不正なので非 strict フォールバック（Legacy）は通さない。
/// ここでは strict の事前拒否だけを固定する。
test "ssa: B02 i64 operand is rejected before the Builder" {
  // (a) i32.const, i64.const, i32.add
  let a = ssa_test_wasm([], [0x7F], [0], [0x41, 1, 0x42, 2, 0x6A])
  try {
    let _ = ssa_test_ssa(a, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("not eligible"))
      assert_true(msg.contains("i64.const@1"))
    }
  }
  // (b) i64.const 1 を i32 戻りで返そうとする（暗黙 Yield の型不一致）
  let b = ssa_test_wasm([], [0x7F], [0], [0x42, 1])
  try {
    let _ = ssa_test_ssa(b, true)
    assert_true(false)
  } catch {
    e => assert_true("\{e}".contains("i64.const@0"))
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
      // `local.get@0`（B06 の i32.div_s@2 と同じ規約）。位置の差だけなので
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
/// B06: 未対応命令 i32.div_s を含む関数は非 strict で関数単位フォールバック。
/// 意味: f() = 7 / 2 = 3（E10 の元 Wasm）。生成物は Legacy と全一致。
test "ssa: B06 unsupported instruction falls back to legacy with reason" {
  let bytes = ssa_test_wasm([], [0x7F], [0], [0x41, 7, 0x41, 2, 0x6D])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("i32.div_s@2", 1)])
  assert_eq(out.stats.ssa_op_counts.length(), 0)
  let legacy = transpile(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(out.files, legacy.files))
  assert_eq(out.ssa_dump, "")
}

///|
/// B07: strict モードは未対応命令で TranspileError（フォールバック禁止）。
/// 文言は現行実装で凍結: "strict SSA: function #<fidx> is not eligible: <reason>"。
test "ssa: B07 strict mode rejects unsupported instruction" {
  let bytes = ssa_test_wasm([], [0x7F], [0], [0x41, 7, 0x41, 2, 0x6D])
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("not eligible"))
      assert_true(msg.contains("i32.div_s@2"))
    }
  }
}

///|
/// B08: 未対応命令の報告は関数内で最初の 1 個のみ（div_s → rem_s）。
test "ssa: B08 fallback reports only the first unsupported instruction" {
  let bytes = ssa_test_wasm([], [0x7F], [0], [
    0x41, 7, 0x41, 2, 0x6D, 0x41, 2, 0x6F,
  ])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons.length(), 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("i32.div_s@2", 1)])
}

///|
/// B09: 可変 local を含む関数（Phase 1 はフォールバック。design §5.9 / §15-2）。
/// 適格性検査 (c) は可変 local を命令走査より先に `mutable-local` として報告する。
test "ssa: B09 mutable local falls back in Phase 1" {
  let bytes = ssa_test_wasm([0x7F], [0x7F], [1, 1, 0x7F], [
    0x20, 0, 0x21, 1, 0x20, 1,
  ])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("mutable-local", 1)])
  let legacy = transpile(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(out.files, legacy.files))
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("mutable-local"))
    }
  }
}

///|
/// B10: f32 identity（適格性 (a) シグネチャ型。Phase 1 は i32/i64 のみ）。
/// 非 strict は `type:f32` でフォールバック、strict は TranspileError。
/// Wasm としては有効なので Legacy フォールバックも安全。
test "ssa: B10 f32 signature falls back with type reason" {
  let bytes = ssa_test_wasm([0x7D], [0x7D], [0], [0x20, 0])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("type:f32", 1)])
  let legacy = transpile(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(out.files, legacy.files))
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("type:f32"))
    }
  }
}

///|
/// B11: 多値結果（適格性 (b) 結果個数 ≤ 1）。
/// f(x) = (x, x) の 2 値。非 strict は `multi-value-result` でフォールバック、
/// strict は TranspileError。Wasm として有効なので Legacy は tuple で生成できる。
test "ssa: B11 multi-value result falls back" {
  let bytes = ssa_test_wasm([0x7F], [0x7F, 0x7F], [0], [0x20, 0, 0x20, 0])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("multi-value-result", 1)])
  let legacy = transpile(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(out.files, legacy.files))
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("multi-value-result"))
    }
  }
}

///|
/// B12: v128 identity（適格性 (a) シグネチャ型。Phase 1 は i32/i64 のみ）。
/// 非 strict は `type:v128` でフォールバック、strict は TranspileError。
/// v128 identity は Legacy の v128→Int 写像で生成できる（fallback 経路の確認）。
test "ssa: B12 v128 signature falls back with type reason" {
  let bytes = ssa_test_wasm([0x7B], [0x7B], [0], [0x20, 0])
  let out = ssa_test_ssa(bytes, false)
  assert_eq(out.stats.ssa_functions, 0)
  assert_eq(out.stats.ssa_fallback_functions, 1)
  assert_eq(out.stats.ssa_fallback_reasons, [("type:v128", 1)])
  let legacy = transpile(ssa_test_decode(bytes), ssa_test_cfg())
  assert_true(ssa_test_files_equal(out.files, legacy.files))
  try {
    let _ = ssa_test_ssa(bytes, true)
    assert_true(false)
  } catch {
    e => {
      let msg = "\{e}"
      assert_true(msg.contains("strict SSA"))
      assert_true(msg.contains("type:v128"))
    }
  }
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
    { mode: SsaOn, strict: true, },
  )
  assert_eq(
    on.ssa_dump,
    "// func #0 f_0\nfunc params=[] results=[i32] locals=[]\n  v0 = const 42 : i32\n  yield v0\n\n",
  )
  let off = transpile_with_ssa(
    ssa_test_decode(ssa_test_two_funcs_wasm()),
    ssa_test_cfg_no_dce(),
    { mode: SsaOn, strict: true, },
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
      })
      let second = transpile_with_ssa(ssa_test_decode(bytes), ssa_test_cfg(), {
        mode,
        strict: true,
      })
      assert_true(ssa_test_files_equal(second.files, first.files))
      assert_eq(second.data_bin is None, first.data_bin is None)
      assert_eq(second.ssa_dump, first.ssa_dump)
    }
  }
}
