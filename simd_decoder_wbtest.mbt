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
    // S2 で `I32x4ExtractLane` を `V128ExtractLane(I32x4, lane)` に統一した
    // （二重表現を避ける。lead 承認済みの期待値変更はこの 1 点のみ）。
    V128ExtractLane(I32x4, lane) => assert_eq(lane, 2)
    _ => abort("instrs[3]: expected V128ExtractLane(I32x4, ..)")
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
  // 0x01（v128.load8x8_s）は S3b、0x0D（i8x16.shuffle）は S4a、0x23
  // （i8x16.eq）は S4c、0x41（f32x4.eq）は S5b で実装済みになり、236 命令
  // すべてが実装済みになった。未知 subopcode の代表は未割当の 0x9A（154）
  // （0x99 i16x8.max_u と 0x9B i16x8.avgr_u の間）にする。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x9A, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 154",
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

// ---------------------------------------------------------------------------
// S2: 整数 lane 命令（23 mnemonics）と v128 の引数/戻り/local。
// ---------------------------------------------------------------------------

///|
/// 0xFD + subopcode（符号なし LEB128）を body に積む。
fn simd_push_sub(body : Array[Int32], sub : Int32) -> Unit {
  body.push(0xFD)
  for b in simd_uleb(sub) {
    body.push(b)
  }
}

///|
/// lane 即値つき命令（extract/replace）を body に積む。
fn simd_push_lane_sub(body : Array[Int32], sub : Int32, lane : Int32) -> Unit {
  simd_push_sub(body, sub)
  body.push(lane)
}

///|
/// memarg 付き 0xFD 命令（subopcode + align + offset、u32 LEB128）を積む。
fn simd_push_memarg_sub(
  body : Array[Int32],
  sub : Int32,
  align : Int32,
  offset : Int32,
) -> Unit {
  simd_push_sub(body, sub)
  for b in simd_uleb(align) {
    body.push(b)
  }
  for b in simd_uleb(offset) {
    body.push(b)
  }
}

///|
/// lane 即値付き memarg 命令（subopcode + memarg + lane のバイナリ順）を積む。
fn simd_push_lane_memarg_sub(
  body : Array[Int32],
  sub : Int32,
  align : Int32,
  offset : Int32,
  lane : Int32,
) -> Unit {
  simd_push_memarg_sub(body, sub, align, offset)
  body.push(lane)
}

///|
/// 任意のセクション列から最小モジュールを作る（型・関数・code section 用）。
fn simd_module_with_sections(sections : Array[(Int32, Array[Int32])]) -> Bytes {
  let out : Array[Int32] = [0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00]
  for sec in sections {
    let (id, payload) = sec
    out.push(id)
    for b in simd_uleb(payload.length()) {
      out.push(b)
    }
    for b in payload {
      out.push(b)
    }
  }
  simd_bytes_of(out)
}

///|
test "simd decode S2: 23 integer lane instructions (lane immediates)" {
  let body : Array[Int32] = [0x00] // local decl count 0
  // splat: i8x16 / i16x8 / i32x4 / i64x2
  simd_push_sub(body, 0x0F)
  simd_push_sub(body, 0x10)
  simd_push_sub(body, 0x11)
  simd_push_sub(body, 0x12)
  // extract: i8x16_s / i8x16_u / i16x8_s / i16x8_u / i32x4 / i64x2
  simd_push_lane_sub(body, 0x15, 15)
  simd_push_lane_sub(body, 0x16, 14)
  simd_push_lane_sub(body, 0x18, 7)
  simd_push_lane_sub(body, 0x19, 6)
  simd_push_lane_sub(body, 0x1B, 3)
  simd_push_lane_sub(body, 0x1D, 1)
  // replace: i8x16 / i16x8 / i32x4 / i64x2
  simd_push_lane_sub(body, 0x17, 13)
  simd_push_lane_sub(body, 0x1A, 5)
  simd_push_lane_sub(body, 0x1C, 2)
  simd_push_lane_sub(body, 0x1E, 0)
  // bitmask: i8x16 / i16x8 / i32x4 / i64x2（0x84/0xA4/0xC4 は 2 バイト LEB）
  simd_push_sub(body, 0x64)
  simd_push_sub(body, 0x84)
  simd_push_sub(body, 0xA4)
  simd_push_sub(body, 0xC4)
  // all_true: i8x16 / i16x8 / i32x4 / i64x2
  simd_push_sub(body, 0x63)
  simd_push_sub(body, 0x83)
  simd_push_sub(body, 0xA3)
  simd_push_sub(body, 0xC3)
  // any_true
  simd_push_sub(body, 0x53)
  body.push(0x0B)

  let m = decode(simd_module_with_body(body))
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 23)
  match instrs[0] {
    V128Splat(I8x16U) => ()
    _ => abort("instrs[0]: expected i8x16.splat")
  }
  match instrs[1] {
    V128Splat(I16x8U) => ()
    _ => abort("instrs[1]: expected i16x8.splat")
  }
  match instrs[2] {
    V128Splat(I32x4) => ()
    _ => abort("instrs[2]: expected i32x4.splat")
  }
  match instrs[3] {
    V128Splat(I64x2) => ()
    _ => abort("instrs[3]: expected i64x2.splat")
  }
  match instrs[4] {
    V128ExtractLane(I8x16S, lane) => assert_eq(lane, 15)
    _ => abort("instrs[4]: expected i8x16.extract_lane_s 15")
  }
  match instrs[5] {
    V128ExtractLane(I8x16U, lane) => assert_eq(lane, 14)
    _ => abort("instrs[5]: expected i8x16.extract_lane_u 14")
  }
  match instrs[6] {
    V128ExtractLane(I16x8S, lane) => assert_eq(lane, 7)
    _ => abort("instrs[6]: expected i16x8.extract_lane_s 7")
  }
  match instrs[7] {
    V128ExtractLane(I16x8U, lane) => assert_eq(lane, 6)
    _ => abort("instrs[7]: expected i16x8.extract_lane_u 6")
  }
  match instrs[8] {
    V128ExtractLane(I32x4, lane) => assert_eq(lane, 3)
    _ => abort("instrs[8]: expected i32x4.extract_lane 3")
  }
  match instrs[9] {
    V128ExtractLane(I64x2, lane) => assert_eq(lane, 1)
    _ => abort("instrs[9]: expected i64x2.extract_lane 1")
  }
  match instrs[10] {
    V128ReplaceLane(I8x16U, lane) => assert_eq(lane, 13)
    _ => abort("instrs[10]: expected i8x16.replace_lane 13")
  }
  match instrs[11] {
    V128ReplaceLane(I16x8U, lane) => assert_eq(lane, 5)
    _ => abort("instrs[11]: expected i16x8.replace_lane 5")
  }
  match instrs[12] {
    V128ReplaceLane(I32x4, lane) => assert_eq(lane, 2)
    _ => abort("instrs[12]: expected i32x4.replace_lane 2")
  }
  match instrs[13] {
    V128ReplaceLane(I64x2, lane) => assert_eq(lane, 0)
    _ => abort("instrs[13]: expected i64x2.replace_lane 0")
  }
  match instrs[14] {
    V128Bitmask(I8x16U) => ()
    _ => abort("instrs[14]: expected i8x16.bitmask")
  }
  match instrs[15] {
    V128Bitmask(I16x8U) => ()
    _ => abort("instrs[15]: expected i16x8.bitmask")
  }
  match instrs[16] {
    V128Bitmask(I32x4) => ()
    _ => abort("instrs[16]: expected i32x4.bitmask")
  }
  match instrs[17] {
    V128Bitmask(I64x2) => ()
    _ => abort("instrs[17]: expected i64x2.bitmask")
  }
  match instrs[18] {
    V128AllTrue(I8x16U) => ()
    _ => abort("instrs[18]: expected i8x16.all_true")
  }
  match instrs[19] {
    V128AllTrue(I16x8U) => ()
    _ => abort("instrs[19]: expected i16x8.all_true")
  }
  match instrs[20] {
    V128AllTrue(I32x4) => ()
    _ => abort("instrs[20]: expected i32x4.all_true")
  }
  match instrs[21] {
    V128AllTrue(I64x2) => ()
    _ => abort("instrs[21]: expected i64x2.all_true")
  }
  match instrs[22] {
    V128AnyTrue => ()
    _ => abort("instrs[22]: expected v128.any_true")
  }
  // 統計キー（instr_mnemonic）が wasm 表記と一致すること。
  let expected = [
    "i8x16.splat", "i16x8.splat", "i32x4.splat", "i64x2.splat", "i8x16.extract_lane_s",
    "i8x16.extract_lane_u", "i16x8.extract_lane_s", "i16x8.extract_lane_u", "i32x4.extract_lane",
    "i64x2.extract_lane", "i8x16.replace_lane", "i16x8.replace_lane", "i32x4.replace_lane",
    "i64x2.replace_lane", "i8x16.bitmask", "i16x8.bitmask", "i32x4.bitmask", "i64x2.bitmask",
    "i8x16.all_true", "i16x8.all_true", "i32x4.all_true", "i64x2.all_true", "v128.any_true",
  ]
  for i, instr in instrs {
    assert_eq(instr_mnemonic(instr), expected[i])
  }
}

///|
test "simd decode S2: lane upper bound + 1 is an explicit DecodeError" {
  // i8x16: 0..15
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x15, 0x10, 0x0B]),
    "i8x16.extract_lane_s lane 16 out of range 0..15",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x17, 0x10, 0x0B]),
    "i8x16.replace_lane lane 16 out of range 0..15",
  )
  // i16x8: 0..7
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x18, 0x08, 0x0B]),
    "i16x8.extract_lane_s lane 8 out of range 0..7",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1A, 0x08, 0x0B]),
    "i16x8.replace_lane lane 8 out of range 0..7",
  )
  // i32x4: 0..3
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1B, 0x04, 0x0B]),
    "i32x4.extract_lane lane 4 out of range 0..3",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1C, 0x04, 0x0B]),
    "i32x4.replace_lane lane 4 out of range 0..3",
  )
  // i64x2: 0..1
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1D, 0x02, 0x0B]),
    "i64x2.extract_lane lane 2 out of range 0..1",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1E, 0x02, 0x0B]),
    "i64x2.replace_lane lane 2 out of range 0..1",
  )
}

///|
test "simd decode S2: missing lane immediate is an explicit DecodeError" {
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x15]),
    "unexpected EOF",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1E]),
    "unexpected EOF",
  )
  // lane の直後で切れた（終端 0x0B が無い）場合も panic しない。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1B, 0x03]),
    "unexpected EOF",
  )
}

///|
test "simd decode S2: unknown/out-of-scope subopcodes are explicit errors" {
  // 0x13（f32x4.splat）/ 0x1F（f32x4.extract_lane）は S5a、0x41（f32x4.eq）・
  // 0x47（f64x2.eq）・0x5E（f32x4.demote_f64x2_zero）は S5b で実装済みに
  // なったため、未割当の 0xB2/0xB3/0xB4（178/179/180）を代表にする。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xB2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 178",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xB3, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 179",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xB4, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 180",
  )
}

///|
test "simd decode S2: 2-byte LEB subopcode for i16x8/i32x4/i64x2 bitmask" {
  let body : Array[Int32] = [0x00]
  simd_push_sub(body, 0x84) // 0x84 0x01
  simd_push_sub(body, 0xA3) // 0xA3 0x01
  simd_push_sub(body, 0xC4) // 0xC4 0x01
  body.push(0x0B)
  let instrs = decode(simd_module_with_body(body)).codes[0].body
  assert_eq(instrs.length(), 3)
  match instrs[0] {
    V128Bitmask(I16x8U) => ()
    _ => abort("expected i16x8.bitmask")
  }
  match instrs[1] {
    V128AllTrue(I32x4) => ()
    _ => abort("expected i32x4.all_true")
  }
  match instrs[2] {
    V128Bitmask(I64x2) => ()
    _ => abort("expected i64x2.bitmask")
  }
}

///|
test "simd decode S2: v128 param/result/local types are decoded" {
  // type 0: (v128) -> (v128)。body: local v128 を 1 個 + local.get 0。
  let type_sec : Array[Int32] = [1, 0x60, 1, 0x7B, 1, 0x7B]
  let func_sec : Array[Int32] = [1, 0]
  let body : Array[Int32] = [0x01, 0x01, 0x7B, 0x20, 0x00, 0x0B]
  let code_payload : Array[Int32] = [1, body.length()]
  for b in body {
    code_payload.push(b)
  }
  let m = decode(
    simd_module_with_sections([(1, type_sec), (3, func_sec), (10, code_payload)]),
  )
  assert_eq(m.types.length(), 1)
  assert_eq(m.types[0].params, [V128])
  assert_eq(m.types[0].results, [V128])
  assert_eq(m.codes[0].locals, [V128])
  match m.codes[0].body[0] {
    LocalGet(0) => ()
    _ => abort("expected local.get 0")
  }
}

// ---------------------------------------------------------------------------
// SIMD S3a: v128.load (0x00) / v128.store (0x0B) + memarg。
// ---------------------------------------------------------------------------

///|
test "simd decode S3a: v128.load/store read u32 LEB memarg" {
  let body : Array[Int32] = [
    0x00, // local decl count 0
     0x41, 0x00, // i32.const 0（addr）
     0xFD, 0x00, 0x04, 0x04, // v128.load align=4 offset=4
     0x41, 0x00, // i32.const 0（addr）
     0xFD, 0x0B, 0x04, 0x80, 0x01, // v128.store align=4 offset=128
     0x0B, // end
  ]
  let instrs = decode(simd_module_with_body(body)).codes[0].body
  assert_eq(instrs.length(), 4) // i32.const + load + i32.const + store（end は含まない）
  match instrs[1] {
    V128Load(ma) => {
      assert_eq(ma.align, 4)
      assert_eq(ma.offset, 4)
    }
    _ => abort("expected v128.load at instruction 1")
  }
  match instrs[3] {
    V128Store(ma) => {
      assert_eq(ma.align, 4)
      assert_eq(ma.offset, 128)
    }
    _ => abort("expected v128.store at instruction 3")
  }
}

///|
test "simd decode S3a: memarg offset is u32 bit-preserved" {
  // offset = 0xFFFFFFFF（5 バイト LEB）。decode は u32 のビットを Int32 で保持する。
  let body : Array[Int32] = [
    0x00, 0xFD, 0x00, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F, // v128.load align=0
     0xFD, 0x0B, 0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F, // v128.store align=0
     0x0B,
  ]
  let instrs = decode(simd_module_with_body(body)).codes[0].body
  match instrs[0] {
    V128Load(ma) => {
      assert_eq(ma.align, 0)
      assert_eq(ma.offset, -1) // 0xFFFFFFFF
    }
    _ => abort("expected v128.load")
  }
  match instrs[1] {
    V128Store(ma) => {
      assert_eq(ma.align, 0)
      assert_eq(ma.offset, -1)
    }
    _ => abort("expected v128.store")
  }
}

///|
test "simd decode S3a: missing/truncated memarg is an explicit DecodeError" {
  // align が無い（0xFD 0x00 の直後がモジュール終端）。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x00]),
    "unexpected EOF",
  )
  // align はあるが offset が無い。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x00, 0x04]),
    "unexpected EOF",
  )
  // store も同じ（align 欠落 / offset 欠落）。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x0B]),
    "unexpected EOF",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x0B, 0x04]),
    "unexpected EOF",
  )
  // memarg の LEB128 が途中で切れる（継続ビットのまま EOF）。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x00, 0x80]),
    "unexpected EOF",
  )
  // memarg の LEB128 が u32 の上限を超える。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x00, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80]),
    "u32 LEB128 overflow",
  )
}

///|
test "simd decode S3a: out-of-scope 0xFD subopcodes stay explicit errors" {
  // 0x02（load8x8_u）・0x07（load8_splat）・0x5C（load32_zero）・0x54
  // （load8_lane）は S3b、0x0E（i8x16.swizzle）は S4a、0x14/0x13（f64x2/f32x4
  // splat）は S5a、0x5E/0x5F/0x42/0x41 は S5b で実装済みになったため、
  // 未割当の 0xAF（175）・0xB0（176）・0xE2（226）・0xEE（238）を代表にする。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xAF, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 175",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xB0, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 176",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xE2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 226",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xEE, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 238",
  )
}

// ---------------------------------------------------------------------------
// SIMD S3b: 残り 20 メモリ命令（widen 6 / splat 4 / zero 2 / lane load 4 /
// lane store 4）。memarg は read_memarg、lane は memarg 直後の 1 バイト。
// ---------------------------------------------------------------------------

///|
test "simd decode S3b: 20 memory instructions and mnemonic table" {
  let body : Array[Int32] = [0x00]
  // widen load 6（すべて 8B 読み）: 0x01..0x06
  simd_push_memarg_sub(body, 0x01, 3, 0)
  simd_push_memarg_sub(body, 0x02, 3, 8)
  simd_push_memarg_sub(body, 0x03, 2, 16)
  simd_push_memarg_sub(body, 0x04, 1, 24)
  simd_push_memarg_sub(body, 0x05, 3, 32)
  simd_push_memarg_sub(body, 0x06, 0, 40)
  // splat load 4: 0x07..0x0A
  simd_push_memarg_sub(body, 0x07, 0, 1)
  simd_push_memarg_sub(body, 0x08, 1, 2)
  simd_push_memarg_sub(body, 0x09, 2, 4)
  simd_push_memarg_sub(body, 0x0A, 3, 8)
  // lane load 4: 0x54..0x57（memarg の後に lane、最大 lane を受理）
  simd_push_lane_memarg_sub(body, 0x54, 0, 100, 15)
  simd_push_lane_memarg_sub(body, 0x55, 1, 102, 7)
  simd_push_lane_memarg_sub(body, 0x56, 2, 104, 3)
  simd_push_lane_memarg_sub(body, 0x57, 3, 108, 1)
  // lane store 4: 0x58..0x5B
  simd_push_lane_memarg_sub(body, 0x58, 0, 200, 14)
  simd_push_lane_memarg_sub(body, 0x59, 1, 202, 6)
  simd_push_lane_memarg_sub(body, 0x5A, 2, 204, 2)
  simd_push_lane_memarg_sub(body, 0x5B, 3, 208, 0)
  // zero load 2: 0x5C..0x5D
  simd_push_memarg_sub(body, 0x5C, 2, 300)
  simd_push_memarg_sub(body, 0x5D, 3, 308)
  body.push(0x0B)

  let instrs = decode(simd_module_with_body(body)).codes[0].body
  assert_eq(instrs.length(), 20)
  // widen load
  match instrs[0] {
    V128LoadExtend(I8x8S, ma) => {
      assert_eq(ma.align, 3)
      assert_eq(ma.offset, 0)
    }
    _ => abort("instrs[0]: expected v128.load8x8_s")
  }
  match instrs[1] {
    V128LoadExtend(I8x8U, ma) => {
      assert_eq(ma.align, 3)
      assert_eq(ma.offset, 8)
    }
    _ => abort("instrs[1]: expected v128.load8x8_u")
  }
  match instrs[2] {
    V128LoadExtend(I16x4S, ma) => {
      assert_eq(ma.align, 2)
      assert_eq(ma.offset, 16)
    }
    _ => abort("instrs[2]: expected v128.load16x4_s")
  }
  match instrs[3] {
    V128LoadExtend(I16x4U, ma) => {
      assert_eq(ma.align, 1)
      assert_eq(ma.offset, 24)
    }
    _ => abort("instrs[3]: expected v128.load16x4_u")
  }
  match instrs[4] {
    V128LoadExtend(I32x2S, ma) => {
      assert_eq(ma.align, 3)
      assert_eq(ma.offset, 32)
    }
    _ => abort("instrs[4]: expected v128.load32x2_s")
  }
  match instrs[5] {
    V128LoadExtend(I32x2U, ma) => {
      assert_eq(ma.align, 0)
      assert_eq(ma.offset, 40)
    }
    _ => abort("instrs[5]: expected v128.load32x2_u")
  }
  // splat load
  match instrs[6] {
    V128LoadSplat(W8, ma) => {
      assert_eq(ma.align, 0)
      assert_eq(ma.offset, 1)
    }
    _ => abort("instrs[6]: expected v128.load8_splat")
  }
  match instrs[7] {
    V128LoadSplat(W16, ma) => {
      assert_eq(ma.align, 1)
      assert_eq(ma.offset, 2)
    }
    _ => abort("instrs[7]: expected v128.load16_splat")
  }
  match instrs[8] {
    V128LoadSplat(W32, ma) => {
      assert_eq(ma.align, 2)
      assert_eq(ma.offset, 4)
    }
    _ => abort("instrs[8]: expected v128.load32_splat")
  }
  match instrs[9] {
    V128LoadSplat(W64, ma) => {
      assert_eq(ma.align, 3)
      assert_eq(ma.offset, 8)
    }
    _ => abort("instrs[9]: expected v128.load64_splat")
  }
  // lane load
  match instrs[10] {
    V128LoadLane(W8, lane, ma) => {
      assert_eq(lane, 15)
      assert_eq(ma.align, 0)
      assert_eq(ma.offset, 100)
    }
    _ => abort("instrs[10]: expected v128.load8_lane")
  }
  match instrs[11] {
    V128LoadLane(W16, lane, ma) => {
      assert_eq(lane, 7)
      assert_eq(ma.align, 1)
      assert_eq(ma.offset, 102)
    }
    _ => abort("instrs[11]: expected v128.load16_lane")
  }
  match instrs[12] {
    V128LoadLane(W32, lane, ma) => {
      assert_eq(lane, 3)
      assert_eq(ma.align, 2)
      assert_eq(ma.offset, 104)
    }
    _ => abort("instrs[12]: expected v128.load32_lane")
  }
  match instrs[13] {
    V128LoadLane(W64, lane, ma) => {
      assert_eq(lane, 1)
      assert_eq(ma.align, 3)
      assert_eq(ma.offset, 108)
    }
    _ => abort("instrs[13]: expected v128.load64_lane")
  }
  // lane store
  match instrs[14] {
    V128StoreLane(W8, lane, ma) => {
      assert_eq(lane, 14)
      assert_eq(ma.align, 0)
      assert_eq(ma.offset, 200)
    }
    _ => abort("instrs[14]: expected v128.store8_lane")
  }
  match instrs[15] {
    V128StoreLane(W16, lane, ma) => {
      assert_eq(lane, 6)
      assert_eq(ma.align, 1)
      assert_eq(ma.offset, 202)
    }
    _ => abort("instrs[15]: expected v128.store16_lane")
  }
  match instrs[16] {
    V128StoreLane(W32, lane, ma) => {
      assert_eq(lane, 2)
      assert_eq(ma.align, 2)
      assert_eq(ma.offset, 204)
    }
    _ => abort("instrs[16]: expected v128.store32_lane")
  }
  match instrs[17] {
    V128StoreLane(W64, lane, ma) => {
      assert_eq(lane, 0)
      assert_eq(ma.align, 3)
      assert_eq(ma.offset, 208)
    }
    _ => abort("instrs[17]: expected v128.store64_lane")
  }
  // zero load
  match instrs[18] {
    V128LoadZero(W32, ma) => {
      assert_eq(ma.align, 2)
      assert_eq(ma.offset, 300)
    }
    _ => abort("instrs[18]: expected v128.load32_zero")
  }
  match instrs[19] {
    V128LoadZero(W64, ma) => {
      assert_eq(ma.align, 3)
      assert_eq(ma.offset, 308)
    }
    _ => abort("instrs[19]: expected v128.load64_zero")
  }
  // mnemonic 表（20 件、仕様名順）。
  let expected : Array[String] = [
    "v128.load8x8_s", "v128.load8x8_u", "v128.load16x4_s", "v128.load16x4_u", "v128.load32x2_s",
    "v128.load32x2_u", "v128.load8_splat", "v128.load16_splat", "v128.load32_splat",
    "v128.load64_splat", "v128.load8_lane", "v128.load16_lane", "v128.load32_lane",
    "v128.load64_lane", "v128.store8_lane", "v128.store16_lane", "v128.store32_lane",
    "v128.store64_lane", "v128.load32_zero", "v128.load64_zero",
  ]
  assert_eq(expected.length(), 20)
  for i, name in expected {
    assert_eq(instr_mnemonic(instrs[i]), name)
  }
}

///|
test "simd decode S3b: lane immediates accept max values and reject out-of-range" {
  // store lane の最大 lane は 8→15 / 16→7 / 32→3 / 64→1。
  let body : Array[Int32] = [0x00]
  simd_push_lane_memarg_sub(body, 0x58, 0, 0, 15)
  simd_push_lane_memarg_sub(body, 0x59, 0, 0, 7)
  simd_push_lane_memarg_sub(body, 0x5A, 0, 0, 3)
  simd_push_lane_memarg_sub(body, 0x5B, 0, 0, 1)
  body.push(0x0B)
  let instrs = decode(simd_module_with_body(body)).codes[0].body
  assert_eq(instrs.length(), 4)
  match instrs[0] {
    V128StoreLane(W8, lane, _) => assert_eq(lane, 15)
    _ => abort("expected v128.store8_lane 15")
  }
  match instrs[1] {
    V128StoreLane(W16, lane, _) => assert_eq(lane, 7)
    _ => abort("expected v128.store16_lane 7")
  }
  match instrs[2] {
    V128StoreLane(W32, lane, _) => assert_eq(lane, 3)
    _ => abort("expected v128.store32_lane 3")
  }
  match instrs[3] {
    V128StoreLane(W64, lane, _) => assert_eq(lane, 1)
    _ => abort("expected v128.store64_lane 1")
  }

  // 範囲外は 8 命令すべて明示 DecodeError（panic しない）。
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
  for case in cases {
    let (sub, lane, msg) = case
    let bad : Array[Int32] = [0x00]
    simd_push_lane_memarg_sub(bad, sub, 0, 0, lane)
    bad.push(0x0B)
    simd_expect_decode_error(simd_module_with_body(bad), msg)
  }
}

///|
test "simd decode S3b: missing/truncated memarg and lane are explicit DecodeError" {
  // widen load: align 欠落・offset 欠落。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x01]),
    "unexpected EOF",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x01, 0x03]),
    "unexpected EOF",
  )
  // splat load: align のみ。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x07, 0x00]),
    "unexpected EOF",
  )
  // zero load: offset 欠落。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x5C, 0x02]),
    "unexpected EOF",
  )
  // lane load: memarg 欠落。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x54]),
    "unexpected EOF",
  )
  // lane load: memarg はあるが lane 即値が欠落。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x54, 0x00, 0x00]),
    "unexpected EOF",
  )
  // lane store: memarg はあるが lane 即値が欠落。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x58, 0x00, 0x00]),
    "unexpected EOF",
  )
  // lane 即値の直後で切れた（終端 0x0B が無い）場合も panic しない。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x54, 0x00, 0x00, 0x03]),
    "unexpected EOF",
  )
  // memarg の LEB128 が途中で切れる。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x03, 0x80]),
    "unexpected EOF",
  )
  // memarg の LEB128 が u32 の上限を超える。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x5D, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80]),
    "u32 LEB128 overflow",
  )
}

///|
test "simd decode S3b: memarg offset is u32 bit-preserved" {
  // offset = 0xFFFFFFFF（5 バイト LEB）。widen load と lane load の両方。
  let body : Array[Int32] = [
    0x00, 0xFD, 0x01, 0x03, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F, // load8x8_s align=3
     0xFD, 0x56, 0x02, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F, 0x01, // load32_lane lane=1
     0x0B,
  ]
  let instrs = decode(simd_module_with_body(body)).codes[0].body
  assert_eq(instrs.length(), 2)
  match instrs[0] {
    V128LoadExtend(I8x8S, ma) => {
      assert_eq(ma.align, 3)
      assert_eq(ma.offset, -1) // 0xFFFFFFFF
    }
    _ => abort("expected v128.load8x8_s")
  }
  match instrs[1] {
    V128LoadLane(W32, lane, ma) => {
      assert_eq(lane, 1)
      assert_eq(ma.align, 2)
      assert_eq(ma.offset, -1)
    }
    _ => abort("expected v128.load32_lane")
  }
}

// ---------------------------------------------------------------------------
// SIMD S4a: v128 論理・bitselect・shuffle/swizzle（7 命令）。
// shuffle（0x0D）は 16 バイトの lane index（各 0..31）を読む。
// ---------------------------------------------------------------------------

///|
/// shuffle の 16 lane index を body に積む。
fn simd_push_shuffle(body : Array[Int32], lanes : Array[Int32]) -> Unit {
  simd_push_sub(body, 0x0D)
  for lane in lanes {
    body.push(lane)
  }
}

///|
test "simd decode S4a: 7 logical/bitselect/shuffle/swizzle instructions and mnemonic table" {
  let body : Array[Int32] = [0x00]
  // shuffle: lane index の境界 0 / 31 と、2 入力のどちら側も指す値を含める。
  let lanes : Array[Int32] = [
    0, 31, 15, 16, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12,
  ]
  simd_push_shuffle(body, lanes)
  simd_push_sub(body, 0x0E) // i8x16.swizzle
  simd_push_sub(body, 0x4D) // v128.not
  simd_push_sub(body, 0x4E) // v128.and
  simd_push_sub(body, 0x4F) // v128.andnot
  simd_push_sub(body, 0x50) // v128.or
  simd_push_sub(body, 0x52) // v128.bitselect
  body.push(0x0B)

  let instrs = decode(simd_module_with_body(body)).codes[0].body
  assert_eq(instrs.length(), 7)
  match instrs[0] {
    I8x16Shuffle(got) => {
      assert_eq(got.length(), 16)
      for i, lane in lanes {
        assert_eq(got[i], lane)
      }
    }
    _ => abort("instrs[0]: expected I8x16Shuffle")
  }
  match instrs[1] {
    I8x16Swizzle => ()
    _ => abort("instrs[1]: expected I8x16Swizzle")
  }
  match instrs[2] {
    V128Not => ()
    _ => abort("instrs[2]: expected V128Not")
  }
  match instrs[3] {
    V128And => ()
    _ => abort("instrs[3]: expected V128And")
  }
  match instrs[4] {
    V128AndNot => ()
    _ => abort("instrs[4]: expected V128AndNot")
  }
  match instrs[5] {
    V128Or => ()
    _ => abort("instrs[5]: expected V128Or")
  }
  match instrs[6] {
    V128Bitselect => ()
    _ => abort("instrs[6]: expected V128Bitselect")
  }
  assert_eq(instr_mnemonic(instrs[0]), "i8x16.shuffle")
  assert_eq(instr_mnemonic(instrs[1]), "i8x16.swizzle")
  assert_eq(instr_mnemonic(instrs[2]), "v128.not")
  assert_eq(instr_mnemonic(instrs[3]), "v128.and")
  assert_eq(instr_mnemonic(instrs[4]), "v128.andnot")
  assert_eq(instr_mnemonic(instrs[5]), "v128.or")
  assert_eq(instr_mnemonic(instrs[6]), "v128.bitselect")
}

///|
test "simd decode S4a: shuffle lane 32 (and 255) is an explicit DecodeError" {
  // 先頭 lane が 32。
  let first : Array[Int32] = [0x00, 0xFD, 0x0D]
  for i = 0; i < 16; i = i + 1 {
    first.push(if i == 0 { 32 } else { i })
  }
  first.push(0x0B)
  simd_expect_decode_error(
    simd_module_with_body(first),
    "i8x16.shuffle lane 32 out of range 0..31",
  )
  // 末尾 lane（index 15）が 32。先頭 15 個は合法。
  let last : Array[Int32] = [0x00, 0xFD, 0x0D]
  for i = 0; i < 15; i = i + 1 {
    last.push(i)
  }
  last.push(32)
  last.push(0x0B)
  simd_expect_decode_error(
    simd_module_with_body(last),
    "i8x16.shuffle lane 32 out of range 0..31",
  )
  // 1 バイトの最大値 255 も範囲外。
  let max : Array[Int32] = [0x00, 0xFD, 0x0D]
  for i = 0; i < 16; i = i + 1 {
    max.push(if i == 7 { 255 } else { 0 })
  }
  max.push(0x0B)
  simd_expect_decode_error(
    simd_module_with_body(max),
    "i8x16.shuffle lane 255 out of range 0..31",
  )
}

///|
test "simd decode S4a: missing/truncated 16-byte shuffle immediates are explicit DecodeError" {
  // subopcode の直後で EOF（0 バイトも無い）。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x0D]),
    "unexpected EOF reading 16 bytes",
  )
  // 15 バイトだけしてモジュールが終わる（16 バイト目欠落）。
  let body15 : Array[Int32] = [0x00, 0xFD, 0x0D]
  for i = 0; i < 15; i = i + 1 {
    body15.push(i)
  }
  simd_expect_decode_error(
    simd_module_with_body(body15),
    "unexpected EOF reading 16 bytes",
  )
  // 3 バイトだけの途中切断も同じ（panic しない）。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x0D, 0x00, 0x1F, 0x01]),
    "unexpected EOF reading 16 bytes",
  )
  // 16 バイト揃った後に 0x0B（end）が無い切断も既存どおり DecodeError。
  let body16 : Array[Int32] = [0x00, 0xFD, 0x0D]
  for i = 0; i < 16; i = i + 1 {
    body16.push(i)
  }
  simd_expect_decode_error(simd_module_with_body(body16), "unexpected EOF")
}

///|
test "simd decode S4a: unknown subopcodes in the S4a range stay explicit errors" {
  // 0x4C は S5b で f64x2.ge として実装済みになったため、未割当の 0x9A（154）
  // （0x99 i16x8.max_u と 0x9B i16x8.avgr_u の間）で確認する。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x9A, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 154",
  )
  // 0x5E は S5b で f32x4.demote_f64x2_zero として実装済みになったため、
  // 未割当の 0xE2（226）で確認する。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xE2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 226",
  )
}

///|
test "simd decode S4b: 17 i8x16 integer ops decode to grouped variants" {
  let subs : Array[Int32] = [
    0x60, 0x61, 0x62, 0x6B, 0x6C, 0x6D, 0x6E, 0x6F, 0x70, 0x71, 0x72, 0x73, 0x76,
    0x77, 0x78, 0x79, 0x7B,
  ]
  let body : Array[Int32] = [0x00]
  for sub in subs {
    body.push(0xFD)
    body.push(sub)
  }
  body.push(0x0B)
  let m = decode(simd_module_with_body(body))
  assert_eq(m.codes.length(), 1)
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 17)
  match instrs[0] {
    I8x16Unary(Abs) => ()
    _ => abort("instrs[0]: expected I8x16Unary(Abs)")
  }
  match instrs[1] {
    I8x16Unary(Neg) => ()
    _ => abort("instrs[1]: expected I8x16Unary(Neg)")
  }
  match instrs[2] {
    I8x16Unary(Popcnt) => ()
    _ => abort("instrs[2]: expected I8x16Unary(Popcnt)")
  }
  match instrs[3] {
    I8x16Shift(Shl) => ()
    _ => abort("instrs[3]: expected I8x16Shift(Shl)")
  }
  match instrs[4] {
    I8x16Shift(ShrS) => ()
    _ => abort("instrs[4]: expected I8x16Shift(ShrS)")
  }
  match instrs[5] {
    I8x16Shift(ShrU) => ()
    _ => abort("instrs[5]: expected I8x16Shift(ShrU)")
  }
  match instrs[6] {
    I8x16Bin(Add) => ()
    _ => abort("instrs[6]: expected I8x16Bin(Add)")
  }
  match instrs[7] {
    I8x16Bin(AddSatS) => ()
    _ => abort("instrs[7]: expected I8x16Bin(AddSatS)")
  }
  match instrs[8] {
    I8x16Bin(AddSatU) => ()
    _ => abort("instrs[8]: expected I8x16Bin(AddSatU)")
  }
  match instrs[9] {
    I8x16Bin(Sub) => ()
    _ => abort("instrs[9]: expected I8x16Bin(Sub)")
  }
  match instrs[10] {
    I8x16Bin(SubSatS) => ()
    _ => abort("instrs[10]: expected I8x16Bin(SubSatS)")
  }
  match instrs[11] {
    I8x16Bin(SubSatU) => ()
    _ => abort("instrs[11]: expected I8x16Bin(SubSatU)")
  }
  match instrs[12] {
    I8x16Bin(MinS) => ()
    _ => abort("instrs[12]: expected I8x16Bin(MinS)")
  }
  match instrs[13] {
    I8x16Bin(MinU) => ()
    _ => abort("instrs[13]: expected I8x16Bin(MinU)")
  }
  match instrs[14] {
    I8x16Bin(MaxS) => ()
    _ => abort("instrs[14]: expected I8x16Bin(MaxS)")
  }
  match instrs[15] {
    I8x16Bin(MaxU) => ()
    _ => abort("instrs[15]: expected I8x16Bin(MaxU)")
  }
  match instrs[16] {
    I8x16Bin(AvgrU) => ()
    _ => abort("instrs[16]: expected I8x16Bin(AvgrU)")
  }
  let names : Array[String] = [
    "i8x16.abs", "i8x16.neg", "i8x16.popcnt", "i8x16.shl", "i8x16.shr_s", "i8x16.shr_u",
    "i8x16.add", "i8x16.add_sat_s", "i8x16.add_sat_u", "i8x16.sub", "i8x16.sub_sat_s",
    "i8x16.sub_sat_u", "i8x16.min_s", "i8x16.min_u", "i8x16.max_s", "i8x16.max_u",
    "i8x16.avgr_u",
  ]
  for i, name in names {
    assert_eq(instr_mnemonic(instrs[i]), name)
  }
}

///|
test "simd decode S4b: i8x16 subopcodes are read as unsigned LEB128" {
  // 0xFB 0x00 = 0x7B（i8x16.avgr_u）の 2 バイト LEB128。
  let m = decode(simd_module_with_body([0x00, 0xFD, 0xFB, 0x00, 0x0B]))
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 1)
  match instrs[0] {
    I8x16Bin(AvgrU) => ()
    _ => abort("expected I8x16Bin(AvgrU) for multi-byte LEB128 subopcode")
  }
  // 0xE0 0x00 = 0x60（i8x16.abs）。
  let m2 = decode(simd_module_with_body([0x00, 0xFD, 0xE0, 0x00, 0x0B]))
  let instrs2 = m2.codes[0].body
  assert_eq(instrs2.length(), 1)
  match instrs2[0] {
    I8x16Unary(Abs) => ()
    _ => abort("expected I8x16Unary(Abs) for multi-byte LEB128 subopcode")
  }
}

///|
test "simd decode S4b: unassigned subopcodes stay explicit errors" {
  // 0x74/0x75/0x7A/0x67 は S5a で f64x2.ceil/floor/trunc と f32x4.ceil として
  // 実装済み、0x5E/0x5F/0x41/0xF8 は S5b で実装済みになったため、未割当の
  // 0xC6（198）・0xD0（208）・0xD3（211）・0xBB（187）を代表にする。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xC6, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 198",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xD0, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 208",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xD3, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 211",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xBB, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 187",
  )
  // S4b 命令の直後で本体が終端しても panic せず DecodeError。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x60]),
    "unexpected EOF",
  )
}

///|
/// S4c の 36 命令の subopcode と kind / mnemonic の対応表（i8x16 10 /
/// i16x8 10 / i32x4 10 / i64x2 6）。
fn simd_s4c_decode_subs() -> Array[Int32] {
  [
    0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F,
    0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C,
    0x3D, 0x3E, 0x3F, 0x40, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xDB,
  ]
}

///|
fn simd_s4c_decode_kinds() -> Array[V128CmpKind] {
  [
    I8x16Eq,
    I8x16Ne,
    I8x16LtS,
    I8x16LtU,
    I8x16GtS,
    I8x16GtU,
    I8x16LeS,
    I8x16LeU,
    I8x16GeS,
    I8x16GeU,
    I16x8Eq,
    I16x8Ne,
    I16x8LtS,
    I16x8LtU,
    I16x8GtS,
    I16x8GtU,
    I16x8LeS,
    I16x8LeU,
    I16x8GeS,
    I16x8GeU,
    I32x4Eq,
    I32x4Ne,
    I32x4LtS,
    I32x4LtU,
    I32x4GtS,
    I32x4GtU,
    I32x4LeS,
    I32x4LeU,
    I32x4GeS,
    I32x4GeU,
    I64x2Eq,
    I64x2Ne,
    I64x2LtS,
    I64x2GtS,
    I64x2LeS,
    I64x2GeS,
  ]
}

///|
fn simd_s4c_decode_names() -> Array[String] {
  [
    "i8x16.eq", "i8x16.ne", "i8x16.lt_s", "i8x16.lt_u", "i8x16.gt_s", "i8x16.gt_u",
    "i8x16.le_s", "i8x16.le_u", "i8x16.ge_s", "i8x16.ge_u", "i16x8.eq", "i16x8.ne",
    "i16x8.lt_s", "i16x8.lt_u", "i16x8.gt_s", "i16x8.gt_u", "i16x8.le_s", "i16x8.le_u",
    "i16x8.ge_s", "i16x8.ge_u", "i32x4.eq", "i32x4.ne", "i32x4.lt_s", "i32x4.lt_u",
    "i32x4.gt_s", "i32x4.gt_u", "i32x4.le_s", "i32x4.le_u", "i32x4.ge_s", "i32x4.ge_u",
    "i64x2.eq", "i64x2.ne", "i64x2.lt_s", "i64x2.gt_s", "i64x2.le_s", "i64x2.ge_s",
  ]
}

///|
test "simd decode S4c: 36 integer compare ops decode to grouped variants" {
  let subs = simd_s4c_decode_subs()
  let kinds = simd_s4c_decode_kinds()
  let names = simd_s4c_decode_names()
  assert_eq(subs.length(), 36)
  assert_eq(kinds.length(), 36)
  assert_eq(names.length(), 36)
  let body : Array[Int32] = [0x00]
  for sub in subs {
    simd_push_sub(body, sub)
  }
  body.push(0x0B)
  let m = decode(simd_module_with_body(body))
  assert_eq(m.codes.length(), 1)
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 36)
  for i = 0; i < 36; i = i + 1 {
    match instrs[i] {
      V128Cmp(kind) => assert_eq(kind, kinds[i])
      _ => abort("instrs[\{i}]: expected V128Cmp")
    }
    assert_eq(instr_mnemonic(instrs[i]), names[i])
  }
}

///|
test "simd decode S4c: compare subopcodes are read as unsigned LEB128" {
  // 0xD6 0x01 = 0xD6（i64x2.eq）。1 バイト固定ではない。
  let m = decode(simd_module_with_body([0x00, 0xFD, 0xD6, 0x01, 0x0B]))
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 1)
  match instrs[0] {
    V128Cmp(I64x2Eq) => ()
    _ => abort("expected V128Cmp(I64x2Eq) for 2-byte LEB128 subopcode")
  }
  // 0xDB 0x01 = 0xDB（i64x2.ge_s）。
  let m2 = decode(simd_module_with_body([0x00, 0xFD, 0xDB, 0x01, 0x0B]))
  let instrs2 = m2.codes[0].body
  assert_eq(instrs2.length(), 1)
  match instrs2[0] {
    V128Cmp(I64x2GeS) => ()
    _ => abort("expected V128Cmp(I64x2GeS) for 2-byte LEB128 subopcode")
  }
  // 0xA3 0x00 = 0x23（i8x16.eq）の非最短 2 バイト表現も受理する。
  let m3 = decode(simd_module_with_body([0x00, 0xFD, 0xA3, 0x00, 0x0B]))
  let instrs3 = m3.codes[0].body
  assert_eq(instrs3.length(), 1)
  match instrs3[0] {
    V128Cmp(I8x16Eq) => ()
    _ => abort("expected V128Cmp(I8x16Eq) for 2-byte LEB128 subopcode")
  }
}

///|
test "simd decode S4c: unknown subopcodes around the compare ranges stay errors" {
  // 0x22 は S5a で f32x4.replace_lane として実装済み、0x47（f64x2.eq）・
  // 0x41/0x42（f32x4.eq/ne）は S5b で実装済みになったため、未割当の
  // 0xA5（165）・0xA6（166）・0xC2（194）で比較系の境界を確認する。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xA5, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 165",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xA6, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 166",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xC2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 194",
  )
  // i64x2 の範囲（0xD6-0xDB）の直前 0xD4（212）は未割当、0xDC（220）は
  // S4f で実装済み。未定義ギャップの 0xD4 を代表にする。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xD4, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 212",
  )
  // 0xDC は S4f、0xE0/0xE1 は S5a でそれぞれ実装済みになったため、未割当の
  // 0xE2（226）で境界を確認する。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xE2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 226",
  )
  // 0xD6 の 2 バイト目が欠落した切断は panic せず DecodeError。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xD6]),
    "unexpected EOF",
  )
}

// ---------------------------------------------------------------------------
// S4d: i16x8 整数演算 18 命令。
// ---------------------------------------------------------------------------

///|
/// S4d の 18 subopcode（単項 2 → q15 → shift 3 → 残り二項 12 の順）。
fn simd_s4d_decode_subs() -> Array[Int32] {
  [
    0x80, 0x81, 0x82, 0x8B, 0x8C, 0x8D, 0x8E, 0x8F, 0x90, 0x91, 0x92, 0x93, 0x95,
    0x96, 0x97, 0x98, 0x99, 0x9B,
  ]
}

///|
/// S4d の 18 mnemonic（subopcode と同じ順）。
fn simd_s4d_decode_names() -> Array[String] {
  [
    "i16x8.abs", "i16x8.neg", "i16x8.q15mulr_sat_s", "i16x8.shl", "i16x8.shr_s",
    "i16x8.shr_u", "i16x8.add", "i16x8.add_sat_s", "i16x8.add_sat_u", "i16x8.sub",
    "i16x8.sub_sat_s", "i16x8.sub_sat_u", "i16x8.mul", "i16x8.min_s", "i16x8.min_u",
    "i16x8.max_s", "i16x8.max_u", "i16x8.avgr_u",
  ]
}

///|
test "simd decode S4d: 18 i16x8 integer ops decode to grouped variants" {
  let subs = simd_s4d_decode_subs()
  let names = simd_s4d_decode_names()
  assert_eq(subs.length(), 18)
  assert_eq(names.length(), 18)
  let body : Array[Int32] = [0x00]
  for sub in subs {
    simd_push_sub(body, sub)
  }
  body.push(0x0B)
  let m = decode(simd_module_with_body(body))
  assert_eq(m.codes.length(), 1)
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 18)

  // 単項 2（abs/neg）。
  match instrs[0] {
    I16x8Unary(Abs) => ()
    _ => abort("instrs[0]: expected I16x8Unary(Abs)")
  }
  match instrs[1] {
    I16x8Unary(Neg) => ()
    _ => abort("instrs[1]: expected I16x8Unary(Neg)")
  }
  // q15mulr_sat_s。
  match instrs[2] {
    I16x8Bin(Q15MulrSatS) => ()
    _ => abort("instrs[2]: expected I16x8Bin(Q15MulrSatS)")
  }
  // shift 3（shl/shr_s/shr_u）。`ShiftKind` は S4b と共通。
  let shifts : Array[ShiftKind] = [Shl, ShrS, ShrU]
  for i, kind in shifts {
    match instrs[3 + i] {
      I16x8Shift(got) => assert_eq(got, kind)
      _ => abort("instrs[\{3 + i}]: expected I16x8Shift")
    }
  }
  // 残り二項 12（add/add_sat_s/add_sat_u/sub/sub_sat_s/sub_sat_u/mul/
  // min_s/min_u/max_s/max_u/avgr_u）。
  let bins : Array[I16x8BinOp] = [
    Add,
    AddSatS,
    AddSatU,
    Sub,
    SubSatS,
    SubSatU,
    Mul,
    MinS,
    MinU,
    MaxS,
    MaxU,
    AvgrU,
  ]
  for i, op in bins {
    match instrs[6 + i] {
      I16x8Bin(got) => assert_eq(got, op)
      _ => abort("instrs[\{6 + i}]: expected I16x8Bin")
    }
  }
  for i, name in names {
    assert_eq(instr_mnemonic(instrs[i]), name)
  }
}

///|
test "simd decode S4d: i16x8 subopcodes are read as unsigned LEB128" {
  // 0x8B 0x01 = 0x8B（i16x8.shl）の 2 バイト LEB128。1 バイト固定ではない。
  let m = decode(simd_module_with_body([0x00, 0xFD, 0x8B, 0x01, 0x0B]))
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 1)
  match instrs[0] {
    I16x8Shift(Shl) => ()
    _ => abort("expected I16x8Shift(Shl) for 2-byte LEB128 subopcode")
  }
  // 0x9B 0x01 = 0x9B（i16x8.avgr_u）。
  let m2 = decode(simd_module_with_body([0x00, 0xFD, 0x9B, 0x01, 0x0B]))
  let instrs2 = m2.codes[0].body
  assert_eq(instrs2.length(), 1)
  match instrs2[0] {
    I16x8Bin(AvgrU) => ()
    _ => abort("expected I16x8Bin(AvgrU) for 2-byte LEB128 subopcode")
  }
  // 0x80 0x81 0x00 = 0x80（i16x8.abs）の非最短 3 バイト表現も受理する。
  let m3 = decode(simd_module_with_body([0x00, 0xFD, 0x80, 0x81, 0x00, 0x0B]))
  let instrs3 = m3.codes[0].body
  assert_eq(instrs3.length(), 1)
  match instrs3[0] {
    I16x8Unary(Abs) => ()
    _ => abort("expected I16x8Unary(Abs) for 3-byte LEB128 subopcode")
  }
  // 0x95 0x01 = 0x95（i16x8.mul）。
  let m4 = decode(simd_module_with_body([0x00, 0xFD, 0x95, 0x01, 0x0B]))
  let instrs4 = m4.codes[0].body
  assert_eq(instrs4.length(), 1)
  match instrs4[0] {
    I16x8Bin(Mul) => ()
    _ => abort("expected I16x8Bin(Mul) for 2-byte LEB128 subopcode")
  }
}

///|
test "simd decode S4d: subopcodes around the i16x8 ranges stay explicit errors" {
  // 0x8A 0x01 = 138 は S4f で i16x8.extend_high_i8x16_u として実装済み、
  // 0x74 (f64x2.ceil) / 0x94 (f64x2.nearest) は S5a、0x5E/0x5F/0x41/0xF8 は
  // S5b で実装済みになったため、未割当の 0xB3（179）・0xB4（180）・
  // 0xC6（198）・0xD3（211）に付け替える。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xB3, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 179",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xB4, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 180",
  )
  // 0x9A 0x01 = 154（未定義）。0x99（max_u）と 0x9B（avgr_u）の間。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x9A, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 154",
  )
  // 0x9C 0x01 = 156 は S4f で i16x8.extmul_low_i8x16_s、0x75 (f64x2.floor)
  // は S5a、0x41 (f32x4.eq) は S5b で実装済みになったため、未割当の
  // 0xC6（198）に付け替える。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xC6, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 198",
  )
  // 0xA0 0x01 = 160（i32x4.abs）は S4e で実装済みのため、未定義ギャップの
  // 0xA2 0x01 = 162 に付け替える（0xA1 neg と 0xA3 all_true の間）。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xA2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 162",
  )
  // 0x7F は S4f、0x7A (f64x2.trunc) は S5a、0xF8 は S5b
  // （i32x4.trunc_sat_f32x4_s）で実装済みになったため、未割当の 0xD3（211）
  // に付け替える。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xD3, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 211",
  )
  // 0x8B の 2 バイト目が欠落した切断は panic せず DecodeError。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x8B]),
    "unexpected EOF",
  )
}

// ---------------------------------------------------------------------------
// S4e: i32x4 / i64x2 整数演算 20 命令。
// ---------------------------------------------------------------------------

///|
/// S4e の 20 subopcode（i32x4 単項 2 → shift 3 → 二項 7 → i64x2 単項 2 →
/// shift 3 → 二項 3 の順）。
fn simd_s4e_decode_subs() -> Array[Int32] {
  [
    0xA0, 0xA1, 0xAB, 0xAC, 0xAD, 0xAE, 0xB1, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xC0,
    0xC1, 0xCB, 0xCC, 0xCD, 0xCE, 0xD1, 0xD5,
  ]
}

///|
/// S4e の 20 mnemonic（subopcode と同じ順）。
fn simd_s4e_decode_names() -> Array[String] {
  [
    "i32x4.abs", "i32x4.neg", "i32x4.shl", "i32x4.shr_s", "i32x4.shr_u", "i32x4.add",
    "i32x4.sub", "i32x4.mul", "i32x4.min_s", "i32x4.min_u", "i32x4.max_s", "i32x4.max_u",
    "i64x2.abs", "i64x2.neg", "i64x2.shl", "i64x2.shr_s", "i64x2.shr_u", "i64x2.add",
    "i64x2.sub", "i64x2.mul",
  ]
}

///|
test "simd decode S4e: 20 i32x4/i64x2 integer ops decode to grouped variants" {
  let subs = simd_s4e_decode_subs()
  let names = simd_s4e_decode_names()
  assert_eq(subs.length(), 20)
  assert_eq(names.length(), 20)
  let body : Array[Int32] = [0x00]
  for sub in subs {
    simd_push_sub(body, sub)
  }
  body.push(0x0B)
  let m = decode(simd_module_with_body(body))
  assert_eq(m.codes.length(), 1)
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 20)

  // i32x4 単項 2（abs/neg）。
  match instrs[0] {
    I32x4Unary(Abs) => ()
    _ => abort("instrs[0]: expected I32x4Unary(Abs)")
  }
  match instrs[1] {
    I32x4Unary(Neg) => ()
    _ => abort("instrs[1]: expected I32x4Unary(Neg)")
  }
  // i32x4 shift 3（shl/shr_s/shr_u）。`ShiftKind` は S4b/S4d と共通。
  let shifts : Array[ShiftKind] = [Shl, ShrS, ShrU]
  for i, kind in shifts {
    match instrs[2 + i] {
      I32x4Shift(got) => assert_eq(got, kind)
      _ => abort("instrs[\{2 + i}]: expected I32x4Shift")
    }
  }
  // i32x4 二項 7（add/sub/mul/min_s/min_u/max_s/max_u）。
  let i32x4_bins : Array[I32x4BinOp] = [Add, Sub, Mul, MinS, MinU, MaxS, MaxU]
  for i, op in i32x4_bins {
    match instrs[5 + i] {
      I32x4Bin(got) => assert_eq(got, op)
      _ => abort("instrs[\{5 + i}]: expected I32x4Bin")
    }
  }
  // i64x2 単項 2（abs/neg）。
  match instrs[12] {
    I64x2Unary(Abs) => ()
    _ => abort("instrs[12]: expected I64x2Unary(Abs)")
  }
  match instrs[13] {
    I64x2Unary(Neg) => ()
    _ => abort("instrs[13]: expected I64x2Unary(Neg)")
  }
  // i64x2 shift 3（shl/shr_s/shr_u）。
  for i, kind in shifts {
    match instrs[14 + i] {
      I64x2Shift(got) => assert_eq(got, kind)
      _ => abort("instrs[\{14 + i}]: expected I64x2Shift")
    }
  }
  // i64x2 二項 3（add/sub/mul。仕様上 min/max はない）。
  let i64x2_bins : Array[I64x2BinOp] = [Add, Sub, Mul]
  for i, op in i64x2_bins {
    match instrs[17 + i] {
      I64x2Bin(got) => assert_eq(got, op)
      _ => abort("instrs[\{17 + i}]: expected I64x2Bin")
    }
  }
  for i, name in names {
    assert_eq(instr_mnemonic(instrs[i]), name)
  }
}

///|
test "simd decode S4e: i32x4/i64x2 subopcodes are read as unsigned LEB128" {
  // 0xA0 0x01 = 0xA0（i32x4.abs）の 2 バイト LEB128。1 バイト固定ではない。
  let m = decode(simd_module_with_body([0x00, 0xFD, 0xA0, 0x01, 0x0B]))
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 1)
  match instrs[0] {
    I32x4Unary(Abs) => ()
    _ => abort("expected I32x4Unary(Abs) for 2-byte LEB128 subopcode")
  }
  // 0xD5 0x01 = 0xD5（i64x2.mul）。
  let m2 = decode(simd_module_with_body([0x00, 0xFD, 0xD5, 0x01, 0x0B]))
  let instrs2 = m2.codes[0].body
  assert_eq(instrs2.length(), 1)
  match instrs2[0] {
    I64x2Bin(Mul) => ()
    _ => abort("expected I64x2Bin(Mul) for 2-byte LEB128 subopcode")
  }
  // 0xA0 0x81 0x00 = 0xA0（i32x4.abs）の非最短 3 バイト表現も受理する。
  let m3 = decode(simd_module_with_body([0x00, 0xFD, 0xA0, 0x81, 0x00, 0x0B]))
  let instrs3 = m3.codes[0].body
  assert_eq(instrs3.length(), 1)
  match instrs3[0] {
    I32x4Unary(Abs) => ()
    _ => abort("expected I32x4Unary(Abs) for 3-byte LEB128 subopcode")
  }
  // 0xCB 0x01 = 0xCB（i64x2.shl）。
  let m4 = decode(simd_module_with_body([0x00, 0xFD, 0xCB, 0x01, 0x0B]))
  let instrs4 = m4.codes[0].body
  assert_eq(instrs4.length(), 1)
  match instrs4[0] {
    I64x2Shift(Shl) => ()
    _ => abort("expected I64x2Shift(Shl) for 2-byte LEB128 subopcode")
  }
}

///|
test "simd decode S4e: subopcodes around the i32x4/i64x2 ranges stay explicit errors" {
  // 0xA2 0x01 = 162（未定義）。i32x4.neg（0xA1）と i32x4.all_true（0xA3）の間。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xA2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 162",
  )
  // 0xAF 0x01 = 175（未定義）。i32x4.add（0xAE）と i32x4.sub（0xB1）の間。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xAF, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 175",
  )
  // 0xB0 0x01 = 176（未定義）。sub（0xB1）の直前。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xB0, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 176",
  )
  // 0xBA 0x01 = 186 は S4f、0xE0/0xE1 (f32x4.abs/neg) は S5a で実装済みに
  // なったため、未割当の 0xE2（226）で境界を確認する。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xE2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 226",
  )
  // 0xBC 0x01 = 188 は S4f で i32x4.extmul_low_i16x8_s、0xF8 は S5b
  // （i32x4.trunc_sat_f32x4_s）として実装済みのため、未割当の 0xD0（208）に
  // 付け替える。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xD0, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 208",
  )
  // 0xC5 0x01 = 197（未定義）。i64x2.bitmask（0xC4）と i64x2.extend_low_i32x4_s
  // （0xC7）の間。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xC5, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 197",
  )
  // 0xCF 0x01 = 207（未定義）。i64x2.add（0xCE）と i64x2.sub（0xD1）の間。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xCF, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 207",
  )
  // 0xD2 0x01 = 210（未定義）。sub（0xD1）と mul（0xD5）の間。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xD2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 210",
  )
  // 0xDC 0x01 = 220 は S4f、0xE3 (f32x4.sqrt) は S5a、0xF9 は S5b
  // （i32x4.trunc_sat_f32x4_u）で実装済みになったため、未割当の 0xD3（211）に
  // 付け替える。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xD3, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 211",
  )
  // 0xD5 の 2 バイト目が欠落した切断は panic せず DecodeError。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xD5]),
    "unexpected EOF",
  )
}

// ---------------------------------------------------------------------------
// S4f: narrow / extend / extmul / extadd_pairwise / dot の 33 命令。
// ---------------------------------------------------------------------------

///|
/// S4f の 33 subopcode（narrow 4 → extadd_pairwise 4 → extend 12 →
/// extmul 12 → dot 1 の順）。
fn simd_s4f_decode_subs() -> Array[Int32] {
  [
    // narrow 4（i8x16.narrow_i16x8_s/u、i16x8.narrow_i32x4_s/u）。
    0x65, 0x66, 0x85, 0x86,
    // extadd_pairwise 4（i16x8/i32x4 の s/u）。
     0x7C, 0x7D, 0x7E, 0x7F,
    // extend 12（i16x8 / i32x4 / i64x2 の low/high s/u）。
     0x87, 0x88, 0x89, 0x8A, 0xA7, 0xA8, 0xA9, 0xAA, 0xC7, 0xC8, 0xC9, 0xCA,
    // extmul 12（i16x8 / i32x4 / i64x2 の low/high s/u）。
     0x9C, 0x9D, 0x9E, 0x9F, 0xBC, 0xBD, 0xBE, 0xBF, 0xDC, 0xDD, 0xDE, 0xDF,
    // dot 1（i32x4.dot_i16x8_s）。
     0xBA,
  ]
}

///|
/// S4f の 33 mnemonic（subopcode と同じ順）。
fn simd_s4f_decode_names() -> Array[String] {
  [
    // narrow 4
    "i8x16.narrow_i16x8_s", "i8x16.narrow_i16x8_u", "i16x8.narrow_i32x4_s", "i16x8.narrow_i32x4_u",
    // extadd_pairwise 4
     "i16x8.extadd_pairwise_i8x16_s", "i16x8.extadd_pairwise_i8x16_u", "i32x4.extadd_pairwise_i16x8_s",
    "i32x4.extadd_pairwise_i16x8_u",
    // extend 12
     "i16x8.extend_low_i8x16_s", "i16x8.extend_high_i8x16_s", "i16x8.extend_low_i8x16_u",
    "i16x8.extend_high_i8x16_u", "i32x4.extend_low_i16x8_s", "i32x4.extend_high_i16x8_s",
    "i32x4.extend_low_i16x8_u", "i32x4.extend_high_i16x8_u", "i64x2.extend_low_i32x4_s",
    "i64x2.extend_high_i32x4_s", "i64x2.extend_low_i32x4_u", "i64x2.extend_high_i32x4_u",
    // extmul 12
     "i16x8.extmul_low_i8x16_s", "i16x8.extmul_high_i8x16_s", "i16x8.extmul_low_i8x16_u",
    "i16x8.extmul_high_i8x16_u", "i32x4.extmul_low_i16x8_s", "i32x4.extmul_high_i16x8_s",
    "i32x4.extmul_low_i16x8_u", "i32x4.extmul_high_i16x8_u", "i64x2.extmul_low_i32x4_s",
    "i64x2.extmul_high_i32x4_s", "i64x2.extmul_low_i32x4_u", "i64x2.extmul_high_i32x4_u",
    // dot 1
     "i32x4.dot_i16x8_s",
  ]
}

///|
test "simd decode S4f: 33 narrow/extend/extmul/extadd_pairwise/dot ops decode to grouped variants" {
  let subs = simd_s4f_decode_subs()
  let names = simd_s4f_decode_names()
  assert_eq(subs.length(), 33)
  assert_eq(names.length(), 33)
  let body : Array[Int32] = [0x00]
  for sub in subs {
    simd_push_sub(body, sub)
  }
  body.push(0x0B)
  let m = decode(simd_module_with_body(body))
  assert_eq(m.codes.length(), 1)
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 33)

  // narrow 4（順序は i8x16_s/u → i16x8_s/u）。
  let narrows : Array[V128NarrowKind] = [
    I8x16I16x8S,
    I8x16I16x8U,
    I16x8I32x4S,
    I16x8I32x4U,
  ]
  for i, kind in narrows {
    match instrs[i] {
      V128Narrow(got) => assert_eq(got, kind)
      _ => abort("instrs[\{i}]: expected V128Narrow")
    }
  }
  // extadd_pairwise 4（i16x8_s/u → i32x4_s/u）。
  let extadds : Array[V128ExtAddKind] = [
    I16x8I8x16S,
    I16x8I8x16U,
    I32x4I16x8S,
    I32x4I16x8U,
  ]
  for i, kind in extadds {
    match instrs[4 + i] {
      V128ExtAddPairwise(got) => assert_eq(got, kind)
      _ => abort("instrs[\{4 + i}]: expected V128ExtAddPairwise")
    }
  }
  // extend 12（各形状 low_s/high_s/low_u/high_u）。
  let extends : Array[V128ExtendKind] = [
    I16x8LowI8x16S,
    I16x8HighI8x16S,
    I16x8LowI8x16U,
    I16x8HighI8x16U,
    I32x4LowI16x8S,
    I32x4HighI16x8S,
    I32x4LowI16x8U,
    I32x4HighI16x8U,
    I64x2LowI32x4S,
    I64x2HighI32x4S,
    I64x2LowI32x4U,
    I64x2HighI32x4U,
  ]
  for i, kind in extends {
    match instrs[8 + i] {
      V128Extend(got) => assert_eq(got, kind)
      _ => abort("instrs[\{8 + i}]: expected V128Extend")
    }
  }
  // extmul 12（各形状 low_s/high_s/low_u/high_u）。
  let extmuls : Array[V128ExtMulKind] = [
    I16x8LowI8x16S,
    I16x8HighI8x16S,
    I16x8LowI8x16U,
    I16x8HighI8x16U,
    I32x4LowI16x8S,
    I32x4HighI16x8S,
    I32x4LowI16x8U,
    I32x4HighI16x8U,
    I64x2LowI32x4S,
    I64x2HighI32x4S,
    I64x2LowI32x4U,
    I64x2HighI32x4U,
  ]
  for i, kind in extmuls {
    match instrs[20 + i] {
      V128ExtMul(got) => assert_eq(got, kind)
      _ => abort("instrs[\{20 + i}]: expected V128ExtMul")
    }
  }
  // dot 1（kind なし）。
  match instrs[32] {
    V128DotI16x8S => ()
    _ => abort("instrs[32]: expected V128DotI16x8S")
  }
  for i, name in names {
    assert_eq(instr_mnemonic(instrs[i]), name)
  }
}

///|
test "simd decode S4f: subopcodes are read as unsigned LEB128" {
  // 0x85 0x01 = 0x85（i16x8.narrow_i32x4_s）の 2 バイト LEB128。1 バイト固定ではない。
  let m = decode(simd_module_with_body([0x00, 0xFD, 0x85, 0x01, 0x0B]))
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 1)
  match instrs[0] {
    V128Narrow(I16x8I32x4S) => ()
    _ => abort("expected V128Narrow(I16x8I32x4S) for 2-byte LEB128 subopcode")
  }
  // 0xDF 0x01 = 0xDF（i64x2.extmul_high_i32x4_u）。
  let m2 = decode(simd_module_with_body([0x00, 0xFD, 0xDF, 0x01, 0x0B]))
  let instrs2 = m2.codes[0].body
  assert_eq(instrs2.length(), 1)
  match instrs2[0] {
    V128ExtMul(I64x2HighI32x4U) => ()
    _ =>
      abort("expected V128ExtMul(I64x2HighI32x4U) for 2-byte LEB128 subopcode")
  }
  // 0xBA 0x01 = 0xBA（i32x4.dot_i16x8_s）。
  let m3 = decode(simd_module_with_body([0x00, 0xFD, 0xBA, 0x01, 0x0B]))
  let instrs3 = m3.codes[0].body
  assert_eq(instrs3.length(), 1)
  match instrs3[0] {
    V128DotI16x8S => ()
    _ => abort("expected V128DotI16x8S for 2-byte LEB128 subopcode")
  }
  // 0xE5 0x00 = 0x65（i8x16.narrow_i16x8_s）の非最短 2 バイト表現も受理する。
  let m4 = decode(simd_module_with_body([0x00, 0xFD, 0xE5, 0x00, 0x0B]))
  let instrs4 = m4.codes[0].body
  assert_eq(instrs4.length(), 1)
  match instrs4[0] {
    V128Narrow(I8x16I16x8S) => ()
    _ =>
      abort("expected V128Narrow(I8x16I16x8S) for non-minimal LEB128 subopcode")
  }
  // 0x9C の 2 バイト目が欠落した切断は panic せず DecodeError。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x9C]),
    "unexpected EOF",
  )
}

///|
test "simd decode S4f: unknown subopcodes around the S4f ranges stay errors" {
  // 0xBB = 187 は未定義（i32x4.dot_i16x8_s 0xBA と i32x4.extmul_low 0xBC の間）。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xBB, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 187",
  )
  // 0xE2 0x01 = 226 は未割当の subopcode（f32x4.neg 0xE1 と f32x4.sqrt 0xE3
  // の間の隙間）で、S5a でも未実装のままエラー。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xE2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 226",
  )
  // 0xEE 0x01 = 238 は未割当の subopcode（f64x2.neg 0xED と f64x2.sqrt 0xEF
  // の間の隙間）で、S5a でも未実装のままエラー。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xEE, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 238",
  )
}

// ---------------------------------------------------------------------------
// S5a: f32x4 / f64x2 浮動小数点命令 36 命令。
// ---------------------------------------------------------------------------

///|
test "simd decode S5a: 36 f32x4/f64x2 float ops decode to grouped variants" {
  let body : Array[Int32] = [0x00]
  // splat 2（f32x4 0x13 / f64x2 0x14）。
  simd_push_sub(body, 0x13)
  simd_push_sub(body, 0x14)
  // lane 4（extract 0x1F/0x21、replace 0x20/0x22、lane 即値は 1 バイト）。
  simd_push_lane_sub(body, 0x1F, 2)
  simd_push_lane_sub(body, 0x20, 3)
  simd_push_lane_sub(body, 0x21, 1)
  simd_push_lane_sub(body, 0x22, 0)
  // 丸め f32x4（ceil/floor/trunc/nearest）。
  for sub in [0x67, 0x68, 0x69, 0x6A] {
    simd_push_sub(body, sub)
  }
  // 丸め f64x2（ceil/floor/trunc/nearest）。
  for sub in [0x74, 0x75, 0x7A, 0x94] {
    simd_push_sub(body, sub)
  }
  // f32x4 abs/neg/sqrt。
  for sub in [0xE0, 0xE1, 0xE3] {
    simd_push_sub(body, sub)
  }
  // f32x4 二項 8（add/sub/mul/div/min/max/pmin/pmax）。
  for sub = 0xE4; sub <= 0xEB; sub = sub + 1 {
    simd_push_sub(body, sub)
  }
  // f64x2 abs/neg/sqrt。
  for sub in [0xEC, 0xED, 0xEF] {
    simd_push_sub(body, sub)
  }
  // f64x2 二項 8（add/sub/mul/div/min/max/pmin/pmax）。
  for sub = 0xF0; sub <= 0xF7; sub = sub + 1 {
    simd_push_sub(body, sub)
  }
  body.push(0x0B)
  let m = decode(simd_module_with_body(body))
  assert_eq(m.codes.length(), 1)
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 36)

  // splat 2。
  match instrs[0] {
    V128SplatF(F32x4) => ()
    _ => abort("instrs[0]: expected V128SplatF(F32x4)")
  }
  match instrs[1] {
    V128SplatF(F64x2) => ()
    _ => abort("instrs[1]: expected V128SplatF(F64x2)")
  }
  // lane 4（lane 即値も一致すること）。
  match instrs[2] {
    V128ExtractLaneF(F32x4, 2) => ()
    _ => abort("instrs[2]: expected V128ExtractLaneF(F32x4, 2)")
  }
  match instrs[3] {
    V128ReplaceLaneF(F32x4, 3) => ()
    _ => abort("instrs[3]: expected V128ReplaceLaneF(F32x4, 3)")
  }
  match instrs[4] {
    V128ExtractLaneF(F64x2, 1) => ()
    _ => abort("instrs[4]: expected V128ExtractLaneF(F64x2, 1)")
  }
  match instrs[5] {
    V128ReplaceLaneF(F64x2, 0) => ()
    _ => abort("instrs[5]: expected V128ReplaceLaneF(F64x2, 0)")
  }
  // 丸め f32x4（6..9）。
  let f32_rounding : Array[FloatUnOp] = [Ceil, Floor, Trunc, Nearest]
  for i, op in f32_rounding {
    match instrs[6 + i] {
      V128FloatUn(F32x4, got) => assert_eq(got, op)
      _ => abort("instrs[\{6 + i}]: expected V128FloatUn(F32x4, ...)")
    }
  }
  // 丸め f64x2（10..13）。
  let f64_rounding : Array[FloatUnOp] = [Ceil, Floor, Trunc, Nearest]
  for i, op in f64_rounding {
    match instrs[10 + i] {
      V128FloatUn(F64x2, got) => assert_eq(got, op)
      _ => abort("instrs[\{10 + i}]: expected V128FloatUn(F64x2, ...)")
    }
  }
  // f32x4 abs/neg/sqrt（14..16）。
  let f32_unary : Array[FloatUnOp] = [Abs, Neg, Sqrt]
  for i, op in f32_unary {
    match instrs[14 + i] {
      V128FloatUn(F32x4, got) => assert_eq(got, op)
      _ => abort("instrs[\{14 + i}]: expected V128FloatUn(F32x4, ...)")
    }
  }
  // f32x4 二項 8（17..24）。
  let f32_binary : Array[FloatBinOp] = [
    Add,
    Sub,
    Mul,
    Div,
    Min,
    Max,
    Pmin,
    Pmax,
  ]
  for i, op in f32_binary {
    match instrs[17 + i] {
      V128FloatBin(F32x4, got) => assert_eq(got, op)
      _ => abort("instrs[\{17 + i}]: expected V128FloatBin(F32x4, ...)")
    }
  }
  // f64x2 abs/neg/sqrt（25..27）。
  let f64_unary : Array[FloatUnOp] = [Abs, Neg, Sqrt]
  for i, op in f64_unary {
    match instrs[25 + i] {
      V128FloatUn(F64x2, got) => assert_eq(got, op)
      _ => abort("instrs[\{25 + i}]: expected V128FloatUn(F64x2, ...)")
    }
  }
  // f64x2 二項 8（28..35）。
  let f64_binary : Array[FloatBinOp] = [
    Add,
    Sub,
    Mul,
    Div,
    Min,
    Max,
    Pmin,
    Pmax,
  ]
  for i, op in f64_binary {
    match instrs[28 + i] {
      V128FloatBin(F64x2, got) => assert_eq(got, op)
      _ => abort("instrs[\{28 + i}]: expected V128FloatBin(F64x2, ...)")
    }
  }
  // 36 mnemonic（subopcode と同じ順）。
  let names : Array[String] = [
    "f32x4.splat", "f64x2.splat", "f32x4.extract_lane", "f32x4.replace_lane", "f64x2.extract_lane",
    "f64x2.replace_lane", "f32x4.ceil", "f32x4.floor", "f32x4.trunc", "f32x4.nearest",
    "f64x2.ceil", "f64x2.floor", "f64x2.trunc", "f64x2.nearest", "f32x4.abs", "f32x4.neg",
    "f32x4.sqrt", "f32x4.add", "f32x4.sub", "f32x4.mul", "f32x4.div", "f32x4.min",
    "f32x4.max", "f32x4.pmin", "f32x4.pmax", "f64x2.abs", "f64x2.neg", "f64x2.sqrt",
    "f64x2.add", "f64x2.sub", "f64x2.mul", "f64x2.div", "f64x2.min", "f64x2.max",
    "f64x2.pmin", "f64x2.pmax",
  ]
  assert_eq(names.length(), 36)
  for i, name in names {
    assert_eq(instr_mnemonic(instrs[i]), name)
  }
  // 36 個が互いに異なる。
  for i = 0; i < 36; i = i + 1 {
    for j = i + 1; j < 36; j = j + 1 {
      assert_true(names[i] != names[j])
    }
  }
}

///|
test "simd decode S5a: every valid lane immediate decodes" {
  let body : Array[Int32] = [0x00]
  for lane = 0; lane < 4; lane = lane + 1 {
    simd_push_lane_sub(body, 0x1F, lane)
    simd_push_lane_sub(body, 0x20, lane)
  }
  for lane = 0; lane < 2; lane = lane + 1 {
    simd_push_lane_sub(body, 0x21, lane)
    simd_push_lane_sub(body, 0x22, lane)
  }
  body.push(0x0B)
  let m = decode(simd_module_with_body(body))
  assert_eq(m.codes.length(), 1)
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 12)
  for lane = 0; lane < 4; lane = lane + 1 {
    match instrs[lane * 2] {
      V128ExtractLaneF(F32x4, got) => assert_eq(got, lane)
      _ => abort("expected f32x4.extract_lane lane \{lane}")
    }
    match instrs[lane * 2 + 1] {
      V128ReplaceLaneF(F32x4, got) => assert_eq(got, lane)
      _ => abort("expected f32x4.replace_lane lane \{lane}")
    }
  }
  for lane = 0; lane < 2; lane = lane + 1 {
    match instrs[8 + lane * 2] {
      V128ExtractLaneF(F64x2, got) => assert_eq(got, lane)
      _ => abort("expected f64x2.extract_lane lane \{lane}")
    }
    match instrs[9 + lane * 2] {
      V128ReplaceLaneF(F64x2, got) => assert_eq(got, lane)
      _ => abort("expected f64x2.replace_lane lane \{lane}")
    }
  }
}

///|
test "simd decode S5a: subopcodes are read as unsigned LEB128" {
  // 0xE0 0x01 = 224（f32x4.abs）の 2 バイト LEB128。
  let m = decode(simd_module_with_body([0x00, 0xFD, 0xE0, 0x01, 0x0B]))
  match m.codes[0].body[0] {
    V128FloatUn(F32x4, Abs) => ()
    _ => abort("expected f32x4.abs for 2-byte LEB128 subopcode")
  }
  // 0x94 0x01 = 148（f64x2.nearest）。
  let m2 = decode(simd_module_with_body([0x00, 0xFD, 0x94, 0x01, 0x0B]))
  match m2.codes[0].body[0] {
    V128FloatUn(F64x2, Nearest) => ()
    _ => abort("expected f64x2.nearest for 2-byte LEB128 subopcode")
  }
  // 0xF7 0x01 = 247（f64x2.pmax）。
  let m3 = decode(simd_module_with_body([0x00, 0xFD, 0xF7, 0x01, 0x0B]))
  match m3.codes[0].body[0] {
    V128FloatBin(F64x2, Pmax) => ()
    _ => abort("expected f64x2.pmax for 2-byte LEB128 subopcode")
  }
  // 0x93 0x00 = 0x13（f32x4.splat）の非最短 2 バイト表現も受理する。
  let m4 = decode(simd_module_with_body([0x00, 0xFD, 0x93, 0x00, 0x0B]))
  match m4.codes[0].body[0] {
    V128SplatF(F32x4) => ()
    _ => abort("expected f32x4.splat for non-minimal LEB128 subopcode")
  }
  // LEB128 の 2 バイト目が欠落した切断は panic せず DecodeError。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xF7]),
    "unexpected EOF",
  )
}

///|
test "simd decode S5a: out-of-range lane immediates are explicit decode errors" {
  // f32x4.extract_lane / replace_lane は 0..3。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1F, 0x04, 0x0B]),
    "f32x4.extract_lane lane 4 out of range 0..3",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x20, 0x04, 0x0B]),
    "f32x4.replace_lane lane 4 out of range 0..3",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1F, 0xFF, 0x0B]),
    "f32x4.extract_lane lane 255 out of range 0..3",
  )
  // f64x2.extract_lane / replace_lane は 0..1。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x21, 0x02, 0x0B]),
    "f64x2.extract_lane lane 2 out of range 0..1",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x22, 0x02, 0x0B]),
    "f64x2.replace_lane lane 2 out of range 0..1",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x21, 0xFF, 0x0B]),
    "f64x2.extract_lane lane 255 out of range 0..1",
  )
}

///|
test "simd decode S5a: missing lane immediates are explicit decode errors" {
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x1F]),
    "unexpected EOF",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x20]),
    "unexpected EOF",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x21]),
    "unexpected EOF",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x22]),
    "unexpected EOF",
  )
}

///|
test "simd decode S5a: unassigned subopcodes stay errors" {
  // 0x41 は S5b の f32x4.eq、0xF8/0xF9 は S5b の
  // i32x4.trunc_sat_f32x4_s/u として実装済みになったため、未割当の
  // 0x9A（154）・0xA5（165）・0xA6（166）を代表にする。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x9A, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 154",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xA5, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 165",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xA6, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 166",
  )
}

// ---------------------------------------------------------------------------
// S5b: f32x4 / f64x2 浮動小数点比較・変換 22 命令。
// ---------------------------------------------------------------------------

///|
/// S5b の 22 subopcode（比較 f32x4 6 → f64x2 6 → demote/promote 2 →
/// trunc_sat_f32x4 2 → convert_i32x4 2 → trunc_sat_f64x2 2 →
/// convert_low_i32x4 2 の順）。
fn simd_s5b_decode_subs() -> Array[Int32] {
  [
    0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4A, 0x4B, 0x4C, 0x5E,
    0x5F, 0xF8, 0xF9, 0xFA, 0xFB, 0xFC, 0xFD, 0xFE, 0xFF,
  ]
}

///|
/// S5b の 22 mnemonic（subopcode と同じ順）。
fn simd_s5b_decode_names() -> Array[String] {
  [
    "f32x4.eq", "f32x4.ne", "f32x4.lt", "f32x4.gt", "f32x4.le", "f32x4.ge", "f64x2.eq",
    "f64x2.ne", "f64x2.lt", "f64x2.gt", "f64x2.le", "f64x2.ge", "f32x4.demote_f64x2_zero",
    "f64x2.promote_low_f32x4", "i32x4.trunc_sat_f32x4_s", "i32x4.trunc_sat_f32x4_u",
    "f32x4.convert_i32x4_s", "f32x4.convert_i32x4_u", "i32x4.trunc_sat_f64x2_s_zero",
    "i32x4.trunc_sat_f64x2_u_zero", "f64x2.convert_low_i32x4_s", "f64x2.convert_low_i32x4_u",
  ]
}

///|
test "simd decode S5b: 22 float compare/convert ops decode to grouped variants" {
  let body : Array[Int32] = [0x00]
  let subs = simd_s5b_decode_subs()
  assert_eq(subs.length(), 22)
  for sub in subs {
    simd_push_sub(body, sub)
  }
  body.push(0x0B)
  let m = decode(simd_module_with_body(body))
  assert_eq(m.codes.length(), 1)
  let instrs = m.codes[0].body
  assert_eq(instrs.length(), 22)

  // 比較 12: f32x4 6（0x41-0x46）→ f64x2 6（0x47-0x4C）。
  let cmp_ops : Array[FloatCmpOp] = [Eq, Ne, Lt, Gt, Le, Ge]
  for i, op in cmp_ops {
    match instrs[i] {
      V128FloatCmp(F32x4, got) => assert_eq(got, op)
      _ => abort("instrs[\{i}]: expected V128FloatCmp(F32x4, ...)")
    }
    match instrs[6 + i] {
      V128FloatCmp(F64x2, got) => assert_eq(got, op)
      _ => abort("instrs[\{6 + i}]: expected V128FloatCmp(F64x2, ...)")
    }
  }
  // 変換 10（12..21）: 1 命令ずつ variant を確認する。
  match instrs[12] {
    V128Convert(F32x4DemoteF64x2Zero) => ()
    _ => abort("instrs[12]: expected f32x4.demote_f64x2_zero")
  }
  match instrs[13] {
    V128Convert(F64x2PromoteLowF32x4) => ()
    _ => abort("instrs[13]: expected f64x2.promote_low_f32x4")
  }
  let convert_kinds : Array[V128ConvertKind] = [
    I32x4TruncSatF32x4S,
    I32x4TruncSatF32x4U,
    F32x4ConvertI32x4S,
    F32x4ConvertI32x4U,
    I32x4TruncSatF64x2SZero,
    I32x4TruncSatF64x2UZero,
    F64x2ConvertLowI32x4S,
    F64x2ConvertLowI32x4U,
  ]
  for i, kind in convert_kinds {
    match instrs[14 + i] {
      V128Convert(got) => assert_eq(got, kind)
      _ => abort("instrs[\{14 + i}]: expected V128Convert(...)")
    }
  }
  // 22 mnemonic（subopcode と同じ順）が一致し、互いに異なる。
  let names = simd_s5b_decode_names()
  assert_eq(names.length(), 22)
  for i, name in names {
    assert_eq(instr_mnemonic(instrs[i]), name)
  }
  for i = 0; i < 22; i = i + 1 {
    for j = i + 1; j < 22; j = j + 1 {
      assert_true(names[i] != names[j])
    }
  }
}

///|
test "simd decode S5b: subopcodes are read as unsigned LEB128" {
  // 0xFC 0x01 = 252（i32x4.trunc_sat_f64x2_s_zero）の 2 バイト LEB128。
  let m = decode(simd_module_with_body([0x00, 0xFD, 0xFC, 0x01, 0x0B]))
  match m.codes[0].body[0] {
    V128Convert(I32x4TruncSatF64x2SZero) => ()
    _ => abort("expected i32x4.trunc_sat_f64x2_s_zero for 2-byte LEB128")
  }
  // 0xFF 0x01 = 255（f64x2.convert_low_i32x4_u）。
  let m2 = decode(simd_module_with_body([0x00, 0xFD, 0xFF, 0x01, 0x0B]))
  match m2.codes[0].body[0] {
    V128Convert(F64x2ConvertLowI32x4U) => ()
    _ => abort("expected f64x2.convert_low_i32x4_u for 2-byte LEB128")
  }
  // 0xC1 0x00 = 65（f32x4.eq）の非最短 2 バイト LEB128 も受理する。
  let m3 = decode(simd_module_with_body([0x00, 0xFD, 0xC1, 0x00, 0x0B]))
  match m3.codes[0].body[0] {
    V128FloatCmp(F32x4, Eq) => ()
    _ => abort("expected f32x4.eq for non-minimal LEB128 subopcode")
  }
  // 0xF8 0x81 0x00 = 0xF8（i32x4.trunc_sat_f32x4_s）の非最短 3 バイト表現。
  let m4 = decode(simd_module_with_body([0x00, 0xFD, 0xF8, 0x81, 0x00, 0x0B]))
  match m4.codes[0].body[0] {
    V128Convert(I32x4TruncSatF32x4S) => ()
    _ => abort("expected i32x4.trunc_sat_f32x4_s for non-minimal LEB128")
  }
  // LEB128 の 2 バイト目が欠落した切断は panic せず DecodeError。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xF8]),
    "unexpected EOF",
  )
}

///|
test "simd decode S5b: unassigned neighbour subopcodes stay explicit errors" {
  // S5b の比較・変換の周辺で未割当の 0x9A（154）・0xC2（194）・0xEE（238）。
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0x9A, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 154",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xC2, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 194",
  )
  simd_expect_decode_error(
    simd_module_with_body([0x00, 0xFD, 0xEE, 0x01, 0x0B]),
    "unsupported 0xFD sub-opcode 238",
  )
}
