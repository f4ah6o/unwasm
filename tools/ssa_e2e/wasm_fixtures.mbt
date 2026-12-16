///|
/// fixtures E 用の手書き Wasm（docs/ssa/fixtures.md §1.1 のセクション配列記法）。
///
/// 各 fixture は 1 関数のみを持ち、export "f" = func 0。既存
/// `wasm2moon_test.mbt` の `make_wasm` と同形（別パッケージからは見えないため
/// ここに局所実装する）。

///|
fn e2e_uleb(n : Int32) -> Array[Int32] {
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
/// 符号付き LEB128（`i32.const` / `i64.const` の即値）。E43 のチェックサム用
/// 定数（負値・32bit の上位ビットを含む値）を安全に埋め込むために使う。
fn e2e_sleb64(v : Int64) -> Array[Int32] {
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
fn e2e_sections(sections : Array[(Int32, Array[Int32])]) -> Bytes {
  let out : Array[Byte] = [
    b'\x00', b'\x61', b'\x73', b'\x6D', b'\x01', b'\x00', b'\x00', b'\x00',
  ]
  for sec in sections {
    let (id, payload) = sec
    out.push(id.to_byte())
    for b in e2e_uleb(payload.length()) {
      out.push(b.to_byte())
    }
    for v in payload {
      out.push(v.to_byte())
    }
  }
  Bytes::from_array(out)
}

///|
/// 共通形（export "f" = func 0）。`body` の末尾 end は自動で付与する。
/// `locals_decl` は非パラメータ local 宣言（例: [0] または [1, 1, 0x7F]）。
fn e2e_module(
  params : Array[Int32],
  results : Array[Int32],
  locals_decl : Array[Int32],
  body : Array[Int32],
) -> Bytes {
  e2e_module_ex([(params, results)], 0, locals_decl, body)
}

///|
/// 型 1 個分の type セクションエントリ（`0x60 params results`）。
fn e2e_type_entry(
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
/// 複数 type を持つモジュール（Phase 3 の `TypeIdx` ブロック型用）。
///
/// `types` の添字がそのまま type index になる。関数（func 0）の型は
/// `func_type_idx`、export "f" = func 0 は共通形と同じ。
fn e2e_module_ex(
  types : Array[(Array[Int32], Array[Int32])],
  func_type_idx : Int32,
  locals_decl : Array[Int32],
  body : Array[Int32],
) -> Bytes {
  let type_sec : Array[Int32] = [types.length()]
  for entry in types {
    let (p, r) = entry
    type_sec.append(e2e_type_entry(p, r))
  }
  let body_full : Array[Int32] = []
  body_full.append(locals_decl)
  body_full.append(body)
  body_full.push(0x0B)
  let code_payload : Array[Int32] = [1]
  code_payload.append(e2e_uleb(body_full.length()))
  code_payload.append(body_full)
  e2e_sections([
    (1, type_sec),
    (3, [1, func_type_idx]),
    (7, [1, 1, 0x66, 0, 0]),
    (10, code_payload),
  ])
}

///|
/// 複数関数・複数 export を持つモジュール（S2 の E42 用）。
///
/// `types` の添字が type index、`func_type_indices[i]` が関数 i の型、
/// `exports` は `(export 名, 関数 index)`、`bodies[i]` は関数 i の
/// `(locals_decl, body)`。body の末尾 end は自動で付与する。
/// export 名は ASCII（e2e の fixture 名のみ）を前提にする。
fn e2e_module_funcs(
  types : Array[(Array[Int32], Array[Int32])],
  func_type_indices : Array[Int32],
  exports : Array[(String, Int32)],
  bodies : Array[(Array[Int32], Array[Int32])],
) -> Bytes {
  let type_sec : Array[Int32] = [types.length()]
  for entry in types {
    let (p, r) = entry
    type_sec.append(e2e_type_entry(p, r))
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
    code_sec.append(e2e_uleb(body_full.length()))
    code_sec.append(body_full)
  }
  e2e_sections([(1, type_sec), (3, func_sec), (7, exp_sec), (10, code_sec)])
}

///|
/// Phase 7-memory-1: 1 memory（32-bit、non-shared）付きのモジュール。
/// `min_pages` は memory の最小ページ数（0 = 0 ページ）。`max_pages` が
/// `Some` なら Wasm の max も付ける。`data` は active data segment の
/// `(offset, bytes)` 列で、空なら 11 セクションを出さない。
/// 関数は `e2e_module` と同じく func 0 = 型 0、export "f" = func 0。
fn e2e_module_mem(
  params : Array[Int32],
  results : Array[Int32],
  locals_decl : Array[Int32],
  body : Array[Int32],
  min_pages : Int32,
  max_pages : Int32?,
  data : Array[(Int32, Array[Int32])],
) -> Bytes {
  let type_sec : Array[Int32] = [1, 0x60]
  type_sec.push(params.length())
  type_sec.append(params)
  type_sec.push(results.length())
  type_sec.append(results)
  // memory section: count=1、flags 0x00（min のみ）または 0x01（min+max）。
  let mem_sec : Array[Int32] = [1]
  match max_pages {
    Some(mx) => {
      mem_sec.push(0x01)
      mem_sec.append(e2e_uleb(min_pages))
      mem_sec.append(e2e_uleb(mx))
    }
    None => {
      mem_sec.push(0x00)
      mem_sec.append(e2e_uleb(min_pages))
    }
  }
  let body_full : Array[Int32] = []
  body_full.append(locals_decl)
  body_full.append(body)
  body_full.push(0x0B)
  let code_payload : Array[Int32] = [1]
  code_payload.append(e2e_uleb(body_full.length()))
  code_payload.append(body_full)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (3, [1, 0]),
    (5, mem_sec),
    // export "f" = func 0 と "memory" = memory 0。memory の export は E47 の
    // 部分 store 不変検査（Node が trap 後に同じインスタンスのメモリを読む）に使う。
    (
      7,
      [
        2, 1, 0x66, 0x00, 0x00, 6, 0x6D, 0x65, 0x6D, 0x6F, 0x72, 0x79, 0x02, 0x00,
      ],
    ),
    (10, code_payload),
  ]
  if data.length() > 0 {
    let data_payload : Array[Int32] = [data.length()]
    for entry in data {
      let (offset, bytes) = entry
      // flags 0 = active memory 0。offset は i32.const の式（end で終端）。
      data_payload.append([0x00, 0x41])
      data_payload.append(e2e_sleb64(offset.to_int64()))
      data_payload.push(0x0B)
      data_payload.append(e2e_uleb(bytes.length()))
      data_payload.append(bytes)
    }
    sections.push((11, data_payload))
  }
  e2e_sections(sections)
}

///|
/// Phase 8: 1 memory（32-bit、shared）付きのモジュール。threads 仕様では
/// shared memory は max 必須のため flags=0x03（has_max | shared）で
/// min/max を両方エンコードする。export "f" = func 0 と "memory" = memory 0
/// は `e2e_module_mem` と同一。data は active data segment の `(offset, bytes)`。
/// SSA の `MEM_SHARED` 定数と runtime の単一スレッド atomic 意味論を
/// Node engine オラクルと比較するために使う。
fn e2e_module_mem_shared(
  params : Array[Int32],
  results : Array[Int32],
  locals_decl : Array[Int32],
  body : Array[Int32],
  min_pages : Int32,
  max_pages : Int32,
  data : Array[(Int32, Array[Int32])],
) -> Bytes {
  let type_sec : Array[Int32] = [1, 0x60]
  type_sec.push(params.length())
  type_sec.append(params)
  type_sec.push(results.length())
  type_sec.append(results)
  // memory section: count=1、flags 0x03（min + max + shared）。
  let mem_sec : Array[Int32] = [1, 0x03]
  mem_sec.append(e2e_uleb(min_pages))
  mem_sec.append(e2e_uleb(max_pages))
  let body_full : Array[Int32] = []
  body_full.append(locals_decl)
  body_full.append(body)
  body_full.push(0x0B)
  let code_payload : Array[Int32] = [1]
  code_payload.append(e2e_uleb(body_full.length()))
  code_payload.append(body_full)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (3, [1, 0]),
    (5, mem_sec),
    (
      7,
      [
        2, 1, 0x66, 0x00, 0x00, 6, 0x6D, 0x65, 0x6D, 0x6F, 0x72, 0x79, 0x02, 0x00,
      ],
    ),
    (10, code_payload),
  ]
  if data.length() > 0 {
    let data_payload : Array[Int32] = [data.length()]
    for entry in data {
      let (offset, bytes) = entry
      data_payload.append([0x00, 0x41])
      data_payload.append(e2e_sleb64(offset.to_int64()))
      data_payload.push(0x0B)
      data_payload.append(e2e_uleb(bytes.length()))
      data_payload.append(bytes)
    }
    sections.push((11, data_payload))
  }
  e2e_sections(sections)
}

///|
/// 16 進文字列を Int にする（`0x` prefix なし）。arg spec の変換用。
fn e2e_parse_hex(s : String) -> Int32 {
  let mut v = 0
  for i = 0; i < s.length(); i = i + 1 {
    let c = s.get_char(i).unwrap()
    let d = if c >= '0' && c <= '9' {
      c.to_int() - '0'.to_int()
    } else if c >= 'a' && c <= 'f' {
      c.to_int() - 'a'.to_int() + 10
    } else if c >= 'A' && c <= 'F' {
      c.to_int() - 'A'.to_int() + 10
    } else {
      0
    }
    v = v * 16 + d
  }
  v
}

///|
/// 16 進文字列を Int64 にする（`0x` prefix なし）。i64 の arg spec 用。
/// 64 ビットのビット列をそのまま Int64 の符号付き値へ写す（2 の補数）。
fn e2e_parse_hex64(s : String) -> Int64 {
  let mut v = 0L
  for i = 0; i < s.length(); i = i + 1 {
    let c = s.get_char(i).unwrap()
    let d = if c >= '0' && c <= '9' {
      c.to_int() - '0'.to_int()
    } else if c >= 'a' && c <= 'f' {
      c.to_int() - 'a'.to_int() + 10
    } else if c >= 'A' && c <= 'F' {
      c.to_int() - 'A'.to_int() + 10
    } else {
      0
    }
    v = v * 16L + d.to_int64()
  }
  v
}

///|
/// UInt32 のリテラル文字列（`0x........U`）。`@simd.*_const` /
/// `*_splat` へ渡す UInt32 引数用（0x80000000 以上も正しく描画する）。
fn e2e_u32_literal(v : Int32) -> String {
  let hex = "0123456789abcdef"
  let sb = StringBuilder(capacity=11)
  sb.write_string("0x")
  for shift = 28; shift >= 0; shift = shift - 4 {
    let nib = (v >> shift) & 0xF
    sb.write_char(hex[nib.to_int()].to_int().unsafe_to_char())
  }
  sb.write_char('U')
  sb.to_string()
}

///|
/// Int32 のビットをリトルエンディアンの 4 バイトにする（`f32.const` 用）。
fn e2e_le32(v : Int32) -> Array[Int32] {
  [
    (v & 0xFF).to_int(),
    ((v >> 8) & 0xFF).to_int(),
    ((v >> 16) & 0xFF).to_int(),
    ((v >> 24) & 0xFF).to_int(),
  ]
}

///|
/// Int64 のビットをリトルエンディアンの 8 バイトにする（`f64.const` 用）。
fn e2e_le64(v : Int64) -> Array[Int32] {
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
/// `f32.const <bits>`（0x43 + 4 バイト LE）。ビット保持（NaN payload・-0.0）。
fn e2e_f32_const(b : Array[Int32], bits : Int32) -> Unit {
  b.push(0x43)
  b.append(e2e_le32(bits))
}

///|
/// `f64.const <bits>`（0x44 + 8 バイト LE）。
fn e2e_f64_const(b : Array[Int32], bits : Int64) -> Unit {
  b.push(0x44)
  b.append(e2e_le64(bits))
}

///|
/// arg spec（`i32:0x...` / `i64:0x...` / `f32:0x...` / `f64:0x...`）を
/// runner 用の MoonBit 引数式にする。float はビットから
/// `Float::reinterpret_from_int` / `.reinterpret_as_double()` で構築し、
/// 十進小数リテラルを経由しない（NaN payload・-0.0 を保持）。
fn e2e_arg_expr(spec : String) -> String {
  if spec.has_prefix("i32:") {
    let bits = spec.unsafe_substring(start=4, end=spec.length())
    let abs = if bits.has_prefix("0x") {
      e2e_parse_hex(bits.unsafe_substring(start=2, end=bits.length()))
    } else {
      e2e_parse_hex(bits)
    }
    // i32 なので符号なしビットを Int として渡す（Wasm の演算は mod 2^32 で同一）
    abs.to_string()
  } else if spec.has_prefix("i64:") {
    let bits = spec.unsafe_substring(start=4, end=spec.length())
    let abs = if bits.has_prefix("0x") {
      e2e_parse_hex64(bits.unsafe_substring(start=2, end=bits.length()))
    } else {
      e2e_parse_hex64(bits)
    }
    "(\{abs.to_string()}L)"
  } else if spec.has_prefix("f32:") {
    let bits = spec.unsafe_substring(start=4, end=spec.length())
    let abs = if bits.has_prefix("0x") {
      e2e_parse_hex(bits.unsafe_substring(start=2, end=bits.length()))
    } else {
      e2e_parse_hex(bits)
    }
    "Float::reinterpret_from_int(\{abs.to_string()})"
  } else if spec.has_prefix("f64:") {
    let bits = spec.unsafe_substring(start=4, end=spec.length())
    let abs = if bits.has_prefix("0x") {
      e2e_parse_hex64(bits.unsafe_substring(start=2, end=bits.length()))
    } else {
      e2e_parse_hex64(bits)
    }
    "(\{abs.to_string()}L).reinterpret_as_double()"
  } else if spec.has_prefix("v128:") {
    // `v128:0x<32 hex>` は 128bit ビット列の big-endian 表記（dump の
    // `0x<hi64><lo64>` と同じ）。i32x4 lane 0..3 = 最下位 8 桁から順に
    // 8 桁ずつ切り出す。
    let raw = spec.unsafe_substring(start=5, end=spec.length())
    let bits = if raw.has_prefix("0x") {
      raw.unsafe_substring(start=2, end=raw.length())
    } else {
      raw
    }
    if bits.length() != 32 {
      abort(
        "v128 arg spec requires 32 hex digits (128-bit big-endian): \{spec}",
      )
    }
    let lanes : Array[String] = []
    for lane = 0; lane < 4; lane = lane + 1 {
      let start = 32 - (lane + 1) * 8
      lanes.push(
        e2e_u32_literal(
          e2e_parse_hex(bits.unsafe_substring(start~, end=start + 8)),
        ),
      )
    }
    "@simd.i32x4_const(\{@common.join_strings(lanes, ", ")})"
  } else {
    abort("unsupported arg spec: \{spec}")
  }
}

// ---------------------------------------------------------------------------
// Phase 7-global: global セクション付きのモジュール（E59）。
// ---------------------------------------------------------------------------

///|
/// global セクションのペイロード（個数を含む）。
fn e2e_globals(entries : Array[Array[Int32]]) -> Array[Int32] {
  let out : Array[Int32] = [entries.length()]
  for e in entries {
    out.append(e)
  }
  out
}

///|
/// 定義 global 1 個分のエントリ（i32、mut フラグ、i32.const init、end）。
fn e2e_global_i32(v : Int32, is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  let out : Array[Int32] = [0x7F, mut_flag, 0x41]
  out.append(e2e_sleb64(v.to_int64()))
  out.push(0x0B)
  out
}

///|
/// 定義 global 1 個分のエントリ（i64）。
fn e2e_global_i64(v : Int64, is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  let out : Array[Int32] = [0x7E, mut_flag, 0x42]
  out.append(e2e_sleb64(v))
  out.push(0x0B)
  out
}

///|
/// 定義 global 1 個分のエントリ（f32、init は IEEE 754 のビット）。
fn e2e_global_f32(bits : Int32, is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  let out : Array[Int32] = [0x7D, mut_flag, 0x43]
  out.append(e2e_le32(bits))
  out.push(0x0B)
  out
}

///|
/// 定義 global 1 個分のエントリ（f64、init は IEEE 754 のビット）。
fn e2e_global_f64(bits : Int64, is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  let out : Array[Int32] = [0x7C, mut_flag, 0x44]
  out.append(e2e_le64(bits))
  out.push(0x0B)
  out
}

///|
/// 定義 global 1 個分のエントリ（v128、init は `v128.const` の 4 個の i32x4
/// lane 値）。LE バイト列へ展開する。
fn e2e_global_v128(lanes : Array[Int32], is_mut : Bool) -> Array[Int32] {
  let mut_flag = if is_mut { 0x01 } else { 0x00 }
  let out : Array[Int32] = [0x7B, mut_flag, 0xFD, 0x0C]
  for lane in lanes {
    out.append(e2e_le32(lane))
  }
  out.push(0x0B)
  out
}

///|
/// Phase 7-global: global セクション付きの 1 関数モジュール（E59）。
/// export "f" = func 0 に加え、`global_exports` の `(名前, global index)` を
/// global export（kind 3）として出す。body の末尾 end は自動で付与する。
fn e2e_module_globals(
  params : Array[Int32],
  results : Array[Int32],
  locals_decl : Array[Int32],
  body : Array[Int32],
  globals_payload : Array[Int32],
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
  code_payload.append(e2e_uleb(body_full.length()))
  code_payload.append(body_full)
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
  e2e_sections([
    (1, type_sec),
    (3, [1, 0]),
    (6, globals_payload),
    (7, exp),
    (10, code_payload),
  ])
}

// ---------------------------------------------------------------------------
// Phase 7-call: 複数関数・global・memory 付きのモジュール（E61）。
// ---------------------------------------------------------------------------

///|
/// Phase 7-call: 複数関数（直接 `call`）用のモジュール。`types` の添字が
/// type index、`func_type_indices[i]` が定義関数 i の型、`bodies[i]` は
/// 関数 i の `(locals_decl, body)`（body の末尾 end は自動付与）、
/// `exports` は `(export 名, 関数 index)`。import 関数は含めない。
/// `globals_payload` は global セクションの完全なペイロード（None なら
/// セクションを出さない）。`memory_min` が Some なら 1 memory（32-bit、
/// min ページ数のみ）を出し、`data` は active data segment の
/// `(offset, bytes)` 列（空なら 11 セクションを出さない）。
fn e2e_module_calls(
  types : Array[(Array[Int32], Array[Int32])],
  func_type_indices : Array[Int32],
  exports : Array[(String, Int32)],
  bodies : Array[(Array[Int32], Array[Int32])],
  globals_payload : Array[Int32]?,
  memory_min : Int32?,
  data : Array[(Int32, Array[Int32])],
) -> Bytes {
  let type_sec : Array[Int32] = [types.length()]
  for entry in types {
    let (p, r) = entry
    type_sec.append(e2e_type_entry(p, r))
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
    code_sec.append(e2e_uleb(body_full.length()))
    code_sec.append(body_full)
  }
  let sections : Array[(Int32, Array[Int32])] = [(1, type_sec), (3, func_sec)]
  match memory_min {
    Some(min_pages) => {
      let mem_sec : Array[Int32] = [1, 0x00]
      mem_sec.append(e2e_uleb(min_pages))
      sections.push((5, mem_sec))
    }
    None => ()
  }
  match globals_payload {
    Some(payload) => sections.push((6, payload))
    None => ()
  }
  sections.push((7, exp_sec))
  sections.push((10, code_sec))
  if data.length() > 0 {
    let data_payload : Array[Int32] = [data.length()]
    for entry in data {
      let (offset, bytes) = entry
      data_payload.append([0x00, 0x41])
      data_payload.append(e2e_sleb64(offset.to_int64()))
      data_payload.push(0x0B)
      data_payload.append(e2e_uleb(bytes.length()))
      data_payload.append(bytes)
    }
    sections.push((11, data_payload))
  }
  e2e_sections(sections)
}

// ---------------------------------------------------------------------------
// Phase 7-indirect: table / elem / global / memory 付きのモジュール（E62）。
// ---------------------------------------------------------------------------

///|
/// Phase 7-indirect: funcref table セクションのペイロード。`mins[i]` が table i
/// の最小要素数（max なし、funcref）。
fn e2e_tables_funcref(mins : Array[Int32]) -> Array[Int32] {
  let out : Array[Int32] = [mins.length()]
  for min in mins {
    out.append([0x70, 0x00])
    out.append(e2e_uleb(min))
  }
  out
}

///|
/// Phase 7-indirect: active elem segment 1 個分（flags 2 = 明示 table index、
/// offset は `i32.const offset`、elemkind 0x00 = funcref）。
fn e2e_elem_active_entry(
  table_idx : Int32,
  offset : Int32,
  func_indices : Array[Int32],
) -> Array[Int32] {
  let out : Array[Int32] = [0x02]
  out.append(e2e_uleb(table_idx))
  out.push(0x41)
  out.append(e2e_sleb64(offset.to_int64()))
  out.append([0x0B, 0x00])
  out.append(e2e_uleb(func_indices.length()))
  out.append(func_indices)
  out
}

///|
/// Phase 7-indirect: elem セクションのペイロード（`entries` は
/// `e2e_elem_active_entry` の列）。
fn e2e_elem_segments(entries : Array[Array[Int32]]) -> Array[Int32] {
  let out : Array[Int32] = [entries.length()]
  for entry in entries {
    out.append(entry)
  }
  out
}

///|
/// Phase 7-indirect: `call_indirect` 用のモジュール。`types` の添字が type
/// index、`func_type_indices[i]` は定義関数 i の型、`bodies[i]` は関数 i の
/// `(locals_decl, body)`（末尾 end は自動付与）、`exports` は `(名前, func
/// index)`。`table_payload` / `globals_payload` / `elem_payload` は各セクションの
/// 完全なペイロード（None ならセクションを出さない）。`memory_min` が Some なら
/// 1 memory（32-bit、min のみ）を出し、`data` は active data segment の
/// `(offset, bytes)` 列（空なら 11 セクションを出さない）。
fn e2e_module_indirect(
  types : Array[(Array[Int32], Array[Int32])],
  func_type_indices : Array[Int32],
  exports : Array[(String, Int32)],
  bodies : Array[(Array[Int32], Array[Int32])],
  table_payload : Array[Int32]?,
  globals_payload : Array[Int32]?,
  elem_payload : Array[Int32]?,
  memory_min : Int32?,
  data : Array[(Int32, Array[Int32])],
) -> Bytes {
  let type_sec : Array[Int32] = [types.length()]
  for entry in types {
    let (p, r) = entry
    type_sec.append(e2e_type_entry(p, r))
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
    code_sec.append(e2e_uleb(body_full.length()))
    code_sec.append(body_full)
  }
  let sections : Array[(Int32, Array[Int32])] = [(1, type_sec), (3, func_sec)]
  match table_payload {
    Some(payload) => sections.push((4, payload))
    None => ()
  }
  match memory_min {
    Some(min_pages) => {
      let mem_sec : Array[Int32] = [1, 0x00]
      mem_sec.append(e2e_uleb(min_pages))
      sections.push((5, mem_sec))
    }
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
  if data.length() > 0 {
    let data_payload : Array[Int32] = [data.length()]
    for entry in data {
      let (offset, bytes) = entry
      data_payload.append([0x00, 0x41])
      data_payload.append(e2e_sleb64(offset.to_int64()))
      data_payload.push(0x0B)
      data_payload.append(e2e_uleb(bytes.length()))
      data_payload.append(bytes)
    }
    sections.push((11, data_payload))
  }
  e2e_sections(sections)
}

///|
/// Phase 7-bulk: 1 memory（32-bit、non-shared）と passive data segment 群を
/// 持つモジュール（export "f" = func 0、型は 1 個）。`passive_data` が空で
/// なければ DataCount セクション（id 12）を Code の前に置き、Data セクション
/// には passive segment（flags=1）を並べる。`body` の末尾 end は自動付与。
fn e2e_module_bulk(
  params : Array[Int32],
  results : Array[Int32],
  locals_decl : Array[Int32],
  body : Array[Int32],
  min_pages : Int32,
  max_pages : Int32?,
  passive_data : Array[Array[Int32]],
) -> Bytes {
  let type_sec : Array[Int32] = [1]
  type_sec.append(e2e_type_entry(params, results))
  let mem_sec : Array[Int32] = [1]
  match max_pages {
    Some(mx) => {
      mem_sec.push(0x01)
      mem_sec.append(e2e_uleb(min_pages))
      mem_sec.append(e2e_uleb(mx))
    }
    None => {
      mem_sec.push(0x00)
      mem_sec.append(e2e_uleb(min_pages))
    }
  }
  let body_full : Array[Int32] = []
  body_full.append(locals_decl)
  body_full.append(body)
  body_full.push(0x0B)
  let code_payload : Array[Int32] = [1]
  code_payload.append(e2e_uleb(body_full.length()))
  code_payload.append(body_full)
  let sections : Array[(Int32, Array[Int32])] = [
    (1, type_sec),
    (3, [1, 0]),
    (5, mem_sec),
    (7, [1, 1, 0x66, 0x00, 0x00]),
  ]
  if passive_data.length() > 0 {
    sections.push((12, e2e_uleb(passive_data.length())))
  }
  sections.push((10, code_payload))
  if passive_data.length() > 0 {
    let data_payload : Array[Int32] = [passive_data.length()]
    for bytes in passive_data {
      data_payload.push(0x01) // passive
      data_payload.append(e2e_uleb(bytes.length()))
      data_payload.append(bytes)
    }
    sections.push((11, data_payload))
  }
  e2e_sections(sections)
}
