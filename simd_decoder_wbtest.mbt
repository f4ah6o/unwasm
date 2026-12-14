///|
/// SIMD S1 の decoder 契約（root `decoder.mbt` の 0xFD 分岐）。
///
/// decode だけを直接呼び、transpile/emitter には依存しない。
/// `0xFD` の subopcode は符号なし LEB128 で読む（1 バイト固定ではない）。
/// 未知 subopcode・切り詰め・不正 LEB・lane 範囲外はすべて DecodeError で、
/// panic しないことを検査する。

///|
fn simd_bytes_of(xs : Array[Int32]) -> Bytes {
  let out : Array[Byte] = []
  for x in xs {
    out.push(x.to_byte())
  }
  Bytes::from_array(out)
}

///|
/// 符号なし LEB128 の最小表現（テスト用）。
fn simd_uleb(n : Int32) -> Array[Int32] {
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
/// ヘッダ + code section 1 個だけの最小モジュール。`body` は関数本体
/// （先頭の local decl count と末尾の 0x0B を含む）。長さは 1 バイト LEB 前提。
fn simd_module_with_body(body : Array[Int32]) -> Bytes {
  let payload : Array[Int32] = [1] // 1 function body
  payload.push(body.length())
  for b in body {
    payload.push(b)
  }
  let out : Array[Int32] = [0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00]
  out.push(10) // code section id
  for b in simd_uleb(payload.length()) {
    out.push(b)
  }
  for b in payload {
    out.push(b)
  }
  simd_bytes_of(out)
}

///|
fn simd_expect_decode_error(bytes : Bytes, needle : String) -> Unit {
  try {
    let m = decode(bytes)
    abort(
      "expected DecodeError containing \"\{needle}\", got \{m.codes.length()} code(s)",
    )
  } catch {
    DecodeError(msg) =>
      if !msg.contains(needle) {
        abort("decode error message \"\{msg}\" does not contain \"\{needle}\"")
      }
  }
}

///|
test "simd decode: v128.const/xor/extract_lane and little-endian words" {
  let body : Array[Int32] = [0x00, 0xFD, 0x0C]
  // 16 バイト 01..10。w0 = 08 07 06 05 04 03 02 01、w1 = 10 0F ... 09。
  for i = 0; i < 16; i = i + 1 {
    body.push(i + 1)
  }
  body.push(0xFD)
  body.push(0x0C)
  for i = 0; i < 16; i = i + 1 {
    body.push(0x10 - i)
  }
  body.push(0xFD)
  body.push(0x51) // v128.xor
  body.push(0xFD)
  body.push(0x1B)
  body.push(0x02) // i32x4.extract_lane 2
  body.push(0x0B)

  let m = decode(simd_module_with_body(body))
  assert_eq(m.codes.length(), 1)
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 4)
  match instrs[0] {
    V128Const(w0, w1) => {
      assert_eq(w0, 0x0807060504030201L)
      assert_eq(w1, 0x100F0E0D0C0B0A09L)
    }
    _ => abort("instrs[0]: expected V128Const")
  }
  match instrs[1] {
    V128Const(w0, w1) => {
      // 逆順に置いたバイト列が LE で読まれること。
      assert_eq(w0, 0x090A0B0C0D0E0F10L)
      assert_eq(w1, 0x0102030405060708L)
    }
    _ => abort("instrs[1]: expected V128Const")
  }
  match instrs[2] {
    V128Xor => ()
    _ => abort("instrs[2]: expected V128Xor")
  }
  match instrs[3] {
    I32x4ExtractLane(lane) => assert_eq(lane, 2)
    _ => abort("instrs[3]: expected I32x4ExtractLane")
  }
  // mnemonic 表（instr_mnemonic）も 3 命令を引ける。
  assert_eq(instr_mnemonic(instrs[0]), "v128.const")
  assert_eq(instr_mnemonic(instrs[1]), "v128.const")
  assert_eq(instr_mnemonic(instrs[2]), "v128.xor")
  assert_eq(instr_mnemonic(instrs[3]), "i32x4.extract_lane")
}

///|
test "simd decode: subopcode is unsigned LEB128 (multi-byte 0x0c)" {
  // 0x8C 0x00 = 0x0C の 2 バイト LEB128。1 バイト固定と仮定していないこと。
  let body : Array[Int32] = [0x00, 0xFD, 0x8C, 0x00]
  for i = 0; i < 16; i = i + 1 {
    body.push(i)
  }
  body.push(0x0B)
  let m = decode(simd_module_with_body(body))
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 1)
  match instrs[0] {
    V128Const(w0, w1) => {
      assert_eq(w0, 0x0706050403020100L)
      assert_eq(w1, 0x0F0E0D0C0B0A0908L)
    }
    _ => abort("expected V128Const for multi-byte LEB128 subopcode")
  }
}

///|
test "simd decode: unknown subopcode is an explicit DecodeError" {
  // v128.load (0x00) は S1 未対応。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x00, 0x0B]),
    "unsupported 0xFD sub-opcode 0",
  )
  // 0x80 0x02 = 256（relaxed SIMD 域）。複数バイト LEB の未対応も明示エラー。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x80, 0x02, 0x0B]),
    "unsupported 0xFD sub-opcode 256",
  )
}

///|
test "simd decode: truncated 16-byte v128.const is an explicit DecodeError" {
  let body : Array[Int32] = [0x00, 0xFD, 0x0C]
  for i = 0; i < 15; i = i + 1 {
    body.push(i + 1)
  }
  // 0x0B も 16 バイト目も無い状態でモジュールが終わる。
  simd_expect_decode_error(
    simd_module_with_body(body),
    "unexpected EOF reading 16 bytes",
  )
}

///|
test "simd decode: invalid LEB128 subopcode is an explicit DecodeError" {
  // 継続ビットが 6 バイト続く（u32 LEB128 の上限超過）。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80]),
    "u32 LEB128 overflow",
  )
}

///|
test "simd decode: i32x4.extract_lane lane 4 is an explicit DecodeError" {
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1B, 0x04, 0x0B]),
    "i32x4.extract_lane lane 4 out of range 0..3",
  )
}

///|
test "simd decode: 0xFD cut before the subopcode is an explicit DecodeError" {
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD]),
    "unexpected EOF",
  )
}

///|
test "simd decode: v128.const bit pattern is preserved (all bytes 0xFF)" {
  let body : Array[Int32] = [0x00, 0xFD, 0x0C]
  for _i = 0; _i < 16; _i = _i + 1 {
    body.push(0xFF)
  }
  body.push(0x0B)
  let m = decode(simd_module_with_body(body))
  match m.codes[0].body[0] {
    V128Const(w0, w1) => {
      assert_eq(w0, -1L)
      assert_eq(w1, -1L)
    }
    _ => abort("expected V128Const")
  }
}
