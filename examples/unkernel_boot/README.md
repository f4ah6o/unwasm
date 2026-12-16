# Pure MoonBit Linux Boot Host (`examples/unkernel_boot`)

Native MoonBit host for booting `unkernel` (`unkernel.wasm`, Linux 7.x) transpiled by `wasm2moon`, with:

- **Single-Binary Linux mode**: Embed `data.bin`, `initrd.bin`, and optionally `disk.img` / `data.img` directly into the native executable via `.incbin` (`moon run tools/build_split_native -- --single-binary`).
- **Cooperative OS-thread task switcher** (`ffi.c`): Implements `unkernel_wasm_switch_to` on Linux (`x86_64`/`arm64`) and macOS (`arm64`).
- **Multi-disk `kwblk` block device** (`kwblk.mbt`): Attaches local `disk.img` (`/dev/wda`) and `data.img` (`/dev/wdb`) with write-through `pwrite`/`fsync`, or falls back to embedded in-memory images when no local file is present.
- **`AF_VSOCK` host bridge** (`vsock.mbt`): Exposes Pure MoonBit host services (`echo` port 1000, `moon-crc32` port 1001, `moon-info` port 1002).

## Building a Single-Binary Linux Executable

1. Transpile `unkernel-up.wasm` into a MoonBit project. For compact binaries and fast boot on trusted Linux guests, enable `--fast-memory` and drop the unused Wasm-in-Wasm JIT subsystem via wildcard `--override` + `--drop-overridden`:

```bash
moon run cmd/main -- unkernel-up.wasm /tmp/linuxwasm2moon f4ah6o/linuxwasm2moon \
  --fast-memory \
  --override ".La64.jit.*,.Lemu.jitcore.*" \
  --drop-overridden
```

2. Copy `examples/unkernel_boot/*` into `/tmp/linuxwasm2moon/cmd/boot/` (renaming `moon.pkg.template` to `moon.pkg`).

3. Link everything—including `data.bin` and `initrd.bin`—into a single standalone executable, compiling cold chunks with `-Os` and the hot interpreter chunk (e.g. `chunk_058` holding `kw_run` / `.La64.decode.exec`) with `-O2`:

```bash
moon run tools/build_split_native -- /tmp/linuxwasm2moon ./moon-linux \
  --single-binary \
  --embed-initrd /path/to/initrd.bin \
  --opt -Os \
  --hot-chunks chunk_058 \
  --hot-opt -O2 \
  --strip
```

Optional flags:

- `--embed-data <path>`: Explicitly specify `data.bin` (auto-detected from `<project_dir>/data.bin` under `--single-binary`).
- `--embed-disk <path>` / `--embed-data-img <path>`: Embed `disk.img` / `data.img` as fallback in-memory `kwblk` images (overridden automatically if a local file with the same name exists in the working directory).
- `--hot-chunks <csv>` / `--hot-opt <flag>`: Override the C compiler optimization flag (default `-O2`) for specific hot chunks while keeping the rest at `--opt -Os`.
- `--static`: Pass `-static` to the linker on Linux to produce a fully static single binary.

Then run the binary from any directory with zero sidecar files:

```bash
./moon-linux
```

## Measured Benchmarks (`unkernel` `v0.3.0-261211-8c60aa6`, `unkernel-up.wasm`)

| Metric | Baseline (`-Os --strip`) | Optimized (`--fast-memory` + JIT drop + degree-norm cluster + `--hot-chunks -O2` + JS minifier v3) | Delta |
| :--- | ---: | ---: | ---: |
| Transpiled chunks / live funcs | 64 chunks / 15,849 | 59 chunks / 14,683 (1,166 JIT funcs dropped) | -5 chunks / -7.4% funcs |
| Native single-binary total (incl. 3.21 MB `data.bin` + `initrd.bin`) | 20.65 MB | **17.52 MB** (code+runtime: **14.31 MB**) | **-3.13 MB (-15.2%)** |
| Native `.text` / `.eh_frame` | 15.25 MB / 1.44 MB | **13.41 MB** / **16 KB** | -12.1% / -98.9% |
| Native Linux 7.3.8+ boot to BusyBox (`base ~ #`, 5-run median) | 315.2 ms | **250.9 ms** | **-20.4% (1.26x faster)** |
| JS split ESM total `.mjs` / `.tar.gz` | 75.52 MB / 16.90 MB | **30.02 MB** / **10.96 MB** | **-60.2% / -35.1%** |
| Node.js `import` time / RSS / HeapUsed | 1,629.2 ms / 207.2 MB / 106.5 MB | **897.6 ms** / **86.6 MB** / **40.7 MB** | **-44.9% / -58.2% / -61.8%** |
| JS bundled ESM (`--bundle`, 53,078 direct calls) | 75.52 MB / 16.90 MB | **29.16 MB** / **10.72 MB** (`import` **883.7 ms**, Heap **38.3 MB**) | **-61.4% / -36.6%** |
