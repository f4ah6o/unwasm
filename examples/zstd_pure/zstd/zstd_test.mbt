///|
test "pure moonbit zstd round-trip and compression ratio" {
  let z = @zstd.Zstd::new()
  // zstd 1.5.x => >= 10500
  assert_true(z.version() >= 10500)

  // 1. Repetitive text compresses dramatically
  let buf = Buffer()
  for _i = 0; _i < 200; _i = _i + 1 {
    buf.write_bytesview(b"Hello Pure MoonBit zstd via unwasm! "[:])
  }
  let input = buf.to_bytes()
  let compressed = match z.compress(input, level=3) {
    Ok(b) => b
    Err(e) => fail(e)
  }
  assert_true(compressed.length() < 200)
  // Standard zstd frame magic: 28 B5 2F FD
  assert_eq(compressed[0], b'\x28')
  assert_eq(compressed[1], b'\xb5')
  assert_eq(compressed[2], b'\x2f')
  assert_eq(compressed[3], b'\xfd')

  let decompressed = match z.decompress(compressed) {
    Ok(b) => b
    Err(e) => fail(e)
  }
  assert_eq(decompressed, input)

  // 2. Empty bytes round-trip
  let empty_c = match z.compress(b"") {
    Ok(b) => b
    Err(e) => fail(e)
  }
  let empty_d = match z.decompress(empty_c) {
    Ok(b) => b
    Err(e) => fail(e)
  }
  assert_eq(empty_d, b"")

  // 3. Invalid frame returns Err
  assert_true(z.decompress(b"not-a-zstd-frame") is Err(_))
}
