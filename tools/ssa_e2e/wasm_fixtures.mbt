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
/// arg spec（`i32:0x...` / `i64:0x...`）を runner 用の MoonBit 引数式にする。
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
  } else {
    abort("unsupported arg spec: \{spec}")
  }
}
