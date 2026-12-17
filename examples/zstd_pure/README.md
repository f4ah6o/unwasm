# Pure MoonBit zstd (`unwasm` example)

Transpiles upstream `facebook/zstd` (`lib/common`, `lib/compress`, `lib/decompress`) via `clang --target=wasm32-wasi` + `unwasm --inline-data` into a 100% Pure MoonBit package with **0 host imports**, **0 C FFI**, and **0 Wasm runtime**.

## Build & Test (all 4 targets: `wasm`, `wasm-gc`, `js`, `native`)

Requires `clang`, `lld` (`wasm-ld`), `wasi-libc`, and `moon`.

```bash
moon run tools/build_example -- zstd /tmp/zstd_pure
```

## API

```moonbit
let z = @zstd.Zstd::new()
let compressed = z.compress(b"hello world", level=3).unwrap()
let restored = z.decompress(compressed).unwrap()
```
