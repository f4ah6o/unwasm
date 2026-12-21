# DuckDB-Wasm legacy exception support

This branch adds the legacy Wasm exception instructions used by the official
DuckDB-Wasm 1.33.1-dev128.0 **base** module. It emits real MoonBit code for
legacy try/catch/catch_all, throw, rethrow and delegate. Uses numeric tagged
payloads and instance-specific tag identity; a Wasm trap remains noncatchable.
The modern try_table/exnref encoding and imported foreign tags are separate
features. Arbitrary JS exceptions are not modeled by this MoonBit-only ABI.

The source-conversion pass emits the full base module. The Node integration
below runs that code with the upstream Emscripten glue; it is a separate
verification stage. The threaded bundle and other versions are separate
targets. Do not strip EH or replace it with traps.

Prerequisites: Linux, Node 24, MoonBit RC2. For the fixture, also install
wasm-tools v1.264.0 (or set WASM_TOOLS to its path).

    bash tools/duckdb_legacy_eh/check.sh
    bash tools/duckdb_legacy_eh/transpile-base.sh /tmp/duckdb-moonbit
    (cd /tmp/duckdb-moonbit && moon check --target js -j 4)

The first command compares generated MoonBit→JS and MoonBit→Native
with V8's original Wasm, including typed payloads, tag mismatch across
instances, rethrow, delegate, and a noncatchable trap. The second command
authenticates the registry archive and Wasm by pinned hashes, emits sources
using the current CLI's default SSA pipeline (which enables all default
`--ssa-simplify` rules unless explicitly overridden), and exits nonzero if
generation fails.
The outputs contain DuckDB's data segments in data.bin, not a Wasm loader.

## Emscripten SQL smoke test (Node)

The narrow prototype replaces the upstream blocking wrapper's engine hook
with split JavaScript compiled from the generated MoonBit. It retains
Emscripten for runtime imports, the official Arrow result adapter, and
WebAssembly.Memory, Global and Tag as host ABI objects. It uses a
custom-section-only Wasm carrier for dylink metadata; the original DuckDB
Wasm engine is not instantiated in the converted lane.

    bash tools/duckdb_legacy_eh/run-sql.sh /tmp/duckdb-sql-proof

Verified with MoonBit 1.0.0-rc2+ca74ebe6d and Node 24.24.0, without further
minification: 54,897 functions linked into 220 ESM chunks. DuckDB reported
v2.0.1; SELECT 42, NULL-aware grouping, a missing-table error, and the exact
64-bit integer 9007199254740993 after that error all passed. The host linked
263 dynamic callbacks during initialization. This checks single-process,
single-thread, in-memory operation. It does not claim dynamically loaded extensions or Wasm
API elimination.

For isolated diagnostics after source generation, the ABI probe exercises
GOT globals, heap sharing and growth, table identity and tagged exceptions
with mock chunk implementations. It cannot demonstrate a positive SQL gate.

    node tools/duckdb_legacy_eh/abi-probe.mjs official-base.wasm generated-dir

The compiler version is intentional: the split ESM stage uses MoonBit RC2's
boxed Result shape for typed raises. Compiler upgrades must rerun the split
fixture, not just the monolithic JS/native fixture.

## Browser smoke tests

After running the Node smoke test above, stage the pinned npm package's
browser host and Arrow dependencies. This example assumes Playwright with
its Chromium installed, or set `CHROME_EXE` to an existing Chromium
headless-shell executable. Set `PLAYWRIGHT_MODULE` to the installed module
path if it is not already in the Node module search path.

    work=/tmp/duckdb-sql-proof
    stage=/tmp/duckdb-browser-stage
    bash tools/duckdb_legacy_eh/stage-browser.sh "$work" "$stage"
    node tools/duckdb_legacy_eh/run-browser.mjs base "$stage" "$work/generated" "$work/split"
    node tools/duckdb_legacy_eh/run-browser.mjs threads "$stage"

The `base` lane starts a module Worker and replaces the official blocking
browser host's engine hook with the split MoonBit output. The original Wasm
is used only by the offline packaging step to reflect its import/export
table and dylink metadata, and the local server denies serving any Wasm file
in this lane. The host still uses WebAssembly API objects (Memory, Global,
Tag and the metadata-only module). No public hosting, OPFS persistence,
dynamic extensions, or production bundle size/performance is tested here.

The `threads` lane is a **positive control using the original official
Wasm**, not a converted engine. It serves the cross-origin-isolation
headers, counts both construction and entry dispatch for nested pthread Workers,
sets and reads a thread limit of two, and asserts an eight-million-row
aggregate as well as the same four basic SQL gates. A passing result here
only verifies the upstream binary and browser environment.

### Verified results (historical pre-SSA baseline)

Baseline: legacy PR #71 / wasm2moon `00932a3225d35f21746129e43e4852315c3ab4fa`
(prior to the SSA-backend port),
DuckDB-Wasm npm `1.33.1-dev128.0`, MoonBit `1.0.0-rc2+ca74ebe6d`,
Chrome for Testing headless `143.0.7499.4`. The converted browser base
passed all four SQL checks; 220 generated chunks plus their ESM index
were served, zero Wasm files were served, and no request returned 404.
The unminified generated ESM files total 879,029,817 bytes (838 MiB),
so this is a local correctness result, not a production bundle.
Node's converted base passed the same checks.

The official threads positive control passed the four SQL checks and the
8,000,000-row aggregate (383,999,175) at `threads=2`. It constructed
eight pthread Workers and dispatched five pthread entries during the
whole control. This is not a measurement of concurrent SQL threads.

### Official threads binary: source conversion and shared memory

On main `0e06458` plus this branch, the pinned `duckdb-threads.wasm`
passes source conversion and split JS linking: all 55,312 functions in
222 chunks with 55,312 registrations. The unminified thread chunk files
and index total 920,260,299 bytes. This is not a claim that the full
Emscripten pthread engine has run SQL.

    bash tools/duckdb_legacy_eh/probe-threads.sh <wasm> <new-generated-dir>
    bash tools/duckdb_legacy_eh/simd/check.sh
    bash tools/check_shared_atomics/check.sh

The probe validates the SHA-pinned Wasm and inventories its instructions.
All 162 distinct fixed-width SIMD opcodes present in the binary are lowered
with scalar MoonBit over two little-endian i64 halves. The SIMD fixture
checks 313 scalar results on both generated JS and Native against the same
Wasm running on V8. This is the pinned profile, not all of Wasm SIMD or
relaxed SIMD. Unsupported instructions still report the exact opcode and
byte offset.

The JS shared-memory target performs actual load/store/RMW/wait/notify via
`Atomics` on a shared `WebAssembly.Memory`. The standalone fixture exercises
original, generated and mixed pairs of real Workers, and checks memory
growth and traps. Non-JS targets (native / wasm) fall back to the
single-threaded scalar memory and atomics implementation rather than
concurrent multi-worker synchronization.

### Compress the browser build and load chunks on demand

Use Node 24 and esbuild 0.25.12 on the split output. Staging the official
pinned npm browser host is the same as in the other browser tests above.

    gen=/tmp/duckdb-threads-generated
    split=/tmp/duckdb-threads-split
    stage=/tmp/duckdb-browser-stage
    compact=/tmp/duckdb-threads-compact
    lazy=/tmp/duckdb-threads-lazy
    bash tools/duckdb_legacy_eh/probe-threads.sh /path/to/duckdb-threads.wasm "$gen"
    moon run --target native tools/build_split_js -- "$gen" "$split"
    node tools/duckdb_legacy_eh/compact-split.mjs "$split" "$gen" "$compact"
    node tools/duckdb_legacy_eh/lazy-split.mjs "$split" "$compact/split" "$lazy"
    bash tools/duckdb_legacy_eh/stage-browser.sh "$work" "$stage"
    W2M_COMPRESSED=1 node tools/duckdb_legacy_eh/run-browser.mjs threads-converted "$stage" "$compact/meta" "$lazy"

Optionally set `ESBUILD` and `CHROME_EXE` to existing pinned executables.
The converted lane uses shared imported memory and a metadata-only carrier;
no original DuckDB Wasm is served. The pinned converted host starts with
four pre-warmed pthreads and can create more. Chromium 143 passed the four
basic SQL checks and the 800,000-row aggregate (38,398,852) with
`threads=2` after incorporating main `43567fc`. A single pre-warmed
pthread is not the SQL configuration: it reproduced a stall during
`db.open` in the same browser. To reproduce the historical boot-size
measurement below, stage a fresh directory with `W2M_PTHREAD_POOL=1`
and run the browser gate with `W2M_BOOT_ONLY=1`. The lazy
loader requires a **classic Worker** and caches each chunk on its first
call. ESM eager output is still available for other hosts. The server
negotiates gzip/Brotli; precompressed assets must be served with the
matching Content-Encoding and Vary headers.

| Official dev128 threads build | Size |
|---|---:|
| Raw split JS + index | 877.6 MiB |
| Minified eager JS + index | 177.3 MiB |
| Eager JS + index, gzip | 33.5 MiB |
| Eager JS + index, Brotli | 21.9 MiB |
| Lazy JS + registry, Brotli, all chunks | 21.6 MiB |
| Lazy JS + registry + data and runtime metadata, Brotli | 23.2 MiB |

In the local cold Chromium boot proof, the converted main Worker and
pthread initialized with **42 of 222 chunks** fetched. Body bytes,
including host assets and repeat requests: **12.2 MiB** (9.4 MiB for
unique URLs, about 71.9 MiB of expanded assets for those URLs). No original Wasm file was served. This is a cold
**initialization** check, not DuckDB converted pthread SQL or a
production performance benchmark. The same loader's small fixture
(`node tools/duckdb_legacy_eh/lazy-check.mjs`) verifies that Chromium
decodes Brotli and never requests an unused chunk.
