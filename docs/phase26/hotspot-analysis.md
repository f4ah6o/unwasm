# Phase 26 Hotspot Analysis (Wave 1 Static & Tooling Handoff)

Prepared by Agent C (V8 Profiling & Hot Function Mapping Engineer) on branch `gemini/phase26-c-v8-profiling` (base `f6dbee57071cba493de5083ecdffc072e59f76fa`).

## New Profiling Tooling

- `tools/phase26/symbol_map.mjs` — side-effect-free reverse symbol map (`unwasm-phase26-symbol-map-v1`) resolving minified/short JS function names (`$aZ`, `$cZ`, `f_123`, chunk exports, and MoonBit-mangled `_M0*` identifiers) back to Wasm function index, original Wasm name (comments / Wasm custom `"name"` section / `w2m_meta.json`), MoonBit `.mbt` file/line, and JS function byte/line size.
- `tools/phase26/profile_stages.mjs` — stage-separated V8 profiler (`unwasm-phase26-stage-profile-v1`) with dynamic Node/V8 flag probing (tested on Node `v18.20.4`), recursion-safe self + inclusive time aggregation, stage markers (`init_esm_compile`, `runtime_init`, `ddl_load`, `sql_exec`, `result_fetch`), and V8 `--trace-opt` / `--trace-deopt` / `--trace-gc` log parsing.
- `tools/phase26/profile_stages.test.mjs` — unit tests covering symbol mapping, side-effect-free guarantee, Wasm name section parsing, V8 flag probing, trace parsing, inclusive/self time math, and stage separation.

---

## Findings for Agent D — Linear Memory Fast Paths

### 1. Getter indirection on every load/store/bounds check
- **`tools/duckdb_legacy_eh/emscripten-core.mjs:147-160`** (`get data()`):
  ```js
  get data() {
    if (view.buffer !== memory.buffer) view = new Uint8Array(memory.buffer);
    return view;
  }
  ```
  Every `self.data` read in generated MoonBit/JS executes a JS property getter comparing `view.buffer !== memory.buffer`.
- **`tools/duckdb_legacy_eh/emscripten-core.mjs:159`** (`get byte_len()`):
  ```js
  get byte_len() { return memory.buffer.byteLength; }
  ```
  Every checked load/store in `emitter_rt.mbt:427-600` (`load_i8_u`, `load_i16_u`, `load_i32`, `load_i64`, `load_f32`, `load_f64`, `store_*`, `check_v128`, `check_bytes`) reads `self.byte_len`, which crosses into `memory.buffer.byteLength` on every access instead of reading a cached scalar field invalidated only on `memory.grow`.
- **`tools/duckdb_legacy_eh/emscripten-core.mjs:157`** (`get pages()`):
  Reads `memory.buffer.byteLength / pg` on every access.
- **`emitter_rt_shared.mbt:213-219`**:
  Shared-memory `Memory::new` duplicates the exact same getter pattern (`get data()`, `get pages()`, `get byte_len()`).

### 2. Per-access expando lookup and alignment/endian checks in JS unchecked accessors
- **`emitter_rt_js.mbt:24-87`** (`js_load_i16_u`, `js_load_i16_s`, `js_load_i32`, `js_load_i64`, `js_load_f32`, `js_load_f64`, `js_store_16`, `js_store_i32`, `js_store_i64`, `js_store_f32`, `js_store_f64`):
  Every single unchecked load/store performs:
  1. `self.data` getter invocation (`emitter_rt_js.mbt:91-141`)
  2. `is_le && ((addr >>>= 0) & alignMask) === 0 && data.byteOffset === 0`
  3. Expando property lookup on the `Uint8Array` instance (`data._w2m_i32 || (data._w2m_i32 = new Int32Array(...))`)
  4. Fallback to `data._w2m_dv` (`DataView`) when unaligned or non-LE.
- **Actionable Recommendation (Agent D):**
  - Maintain direct plain fields on `mem` (e.g. `mem.u8`, `mem.i32`, `mem.u16`, `mem.i16`, `mem.i64`, `mem.f32`, `mem.f64`, `mem.dv`, `mem.byte_len_cached`) initialized at instantiation (`emscripten-core.mjs:144-162` and `emitter_rt_shared.mbt:209-221`) and refreshed **only** at `memory.grow` / buffer-resize invalidation boundaries:
    - `emscripten-core.mjs:154` (`set data`)
    - `emitter_rt_shared.mbt:236` (`Memory::grow` for shared memory)
    - `emitter_rt.mbt:635-637` (`Memory::grow` for scalar memory)
    - `Runtime::restore` / snapshot reload paths if `mem.data` is replaced
  - Pass `mem` (or direct cached `Int32Array`/`Float64Array`) directly instead of attaching `_w2m_*` expandos on `Uint8Array` instances, eliminating getter overhead and expando IC lookups in V8 TurboFan.
  - Note: Keep `emscripten-core.mjs` external-grow safety for host-initiated `memory.grow` (either guard by checking `memory.buffer.byteLength !== cachedByteLen` once per function entry/loop preheader, or refresh on known grow sites + host wrapper).

---

## Findings for Agent E — ESM Startup & Code Size

### 1. Split mode uses `minify_js_chunk` (Pass 2B closure wrappers enabled)
- **`tools/build_split_js/main.mbt:320-326`**:
  In non-bundle split mode with `--minify`, `build_split_js` calls `@common.minify_js_chunk(raw_js)`.
- **`tools/common/js_minify.mbt:1346-1359`**:
  `minify_js_chunk` enables Pass 2B (`$0`/`$1`/`$2` arrow-function wrappers around `BigInt.asUintN`/`BigInt.asIntN`), whereas `minify_js_chunk_fast` (`js_minify.mbt:1357-1359`) explicitly disables Pass 2B so V8 TurboFan can lower `BigInt.asUintN(64, ...)` and `Number(BigInt.asIntN(32, ...))|0` inline without closure call overhead or BigInt heap boxing.
- **Actionable Recommendation (Agent E):**
  - Switch/flag-gate `tools/build_split_js/main.mbt:322` to benchmark `minify_js_chunk_fast` vs `minify_js_chunk` for both startup size (raw + gzip/brotli) and SQL exec throughput.

### 2. Per-chunk linking duplicates MoonBit runtime/stdlib declarations
- **`tools/build_split_js/main.mbt:261-276`**:
  Each chunk is linked independently via `moonc link-core <core_deps...> rt.core chunk_N.core -js-format esm`. In non-bundle split mode, every `chunk_N.mjs` carries its own copy of stdlib/runtime helpers, increasing total parse/compile work and ESM graph weight.
- **`tools/common/js_bundle.mbt:451-496`**:
  `bundle_js_chunks` already deduplicates identical top-level declarations (`seen_decls` exact-string match, `seen_other` exact-string match) and devirtualizes `rt.fn_sig_S[slot](` calls (`devirtualize_static_fn_sig_calls` at `js_bundle.mbt:344-431`).
- **`tools/common/lazy_js.mbt:116-160`**:
  `--lazy` avoids eagerly compiling all chunks at startup by using `chunkAssigns` and `addressTakenBySig` from `w2m_meta.json`.
- **Actionable Recommendation (Agent E):**
  - Measure per-chunk duplicate helper overhead using `symbol_map.mjs` (`byte_size`, `line_count`) across split chunks.
  - Evaluate hoisting shared `rt` / stdlib helpers into a shared ESM module in split/lazy mode (or improving `seen_decls` deduplication in `js_bundle.mbt:469-484` when declaration names collide with slightly different whitespace/formatting).
  - Track `init_esm_compile` separately from `sql_exec` using `profile_stages.mjs` so startup improvements are never conflated with query execution.

---

## Findings for Agent F — Hot Generated Functions & Control Flow

### 1. Static indirect call promotion guard cap and fallback
- **`icall_promote.mbt:9-31, 61-84`**:
  `ICALL_PROMOTE_MAX_CANDIDATES = 4`. Only `CallIndirect(typeidx, tableidx)` sites on immutable, statically known tables with `1 <= |S| <= 4` matching canonical `sig_id` candidates are promoted to guarded direct `Call(func_idx)` branches.
  - Sites with `|S| >= 5` remain full `CallIndirect` (`rt.fn_sig_S[slot](...)`) even if one or two targets dominate dynamically.
  - Guarded branches emit an `If(TypeIdx(typeidx), ...)` wrapper preserving the `LocalGet(tmp_idx); CallIndirect(...)` fallback.
- **Actionable Recommendation (Agent F):**
  - Use `profile_stages.mjs` + `--trace-deopt` + `symbol_map.mjs` to identify hot `indirect_call` / `polymorphic_site` functions in DuckDB SQL execution.
  - Consider raising/profiling `ICALL_PROMOTE_MAX_CANDIDATES` selectively for hot functions or adding a fast-path check for the top-K candidates before falling back to `CallIndirect`.

### 2. `br_table` lowering: `match` vs linear `if != k` chain
- **`internal/moon_backend/lower_codegen.mbt:287-364`** (`emit_br_table`):
  - When `ctx.enable_expr` is `true` (`lower_codegen.mbt:302-348`), duplicate targets are grouped into a `@moon_ast.Match(...)` expression (which compiles to JS `switch` or branch cascade).
  - When `ctx.enable_expr` is `false` (`lower_codegen.mbt:349-363`), `emit_br_table` emits a flat linear sequence of `if (idx != k) {} else { branch }` statements plus default. For large dispatch tables, this creates O(N) branch checks on the hot path and inflates generated JS function byte size, hurting V8 TurboFan inlining budgets.
- **Actionable Recommendation (Agent F):**
  - Inspect top-30 functions tagged `branch_dispatcher` by `profile_stages.mjs` (especially those with large `byte_size` / `line_count` from `symbol_map.mjs`).
  - Ensure large `br_table`s lower to JS `switch` (via `ctx.enable_expr` grouping or direct switch emission) and verify with `--trace-opt` / `--trace-deopt` that TurboFan compiles them without bailing out.

### 3. Minifier Pass 2B BigInt arrow wrappers in hot loops
- **`tools/common/js_minify.mbt:1351-1359`**:
  Pass 2B wraps `BigInt.asUintN` / `BigInt.asIntN` in `$0`/`$1`/`$2` helper closures. Disabling Pass 2B (`minify_js_chunk_fast`) keeps them inline for V8 TurboFan native 64-bit lowering.
- **Actionable Recommendation (Agent F):**
  - Cross-check any `bigint_box` / `deoptimized` hotspots reported by `profile_stages.mjs` against Pass 2B wrapper usage.

---

## Reproducible Profiling Commands (Node 18/22/24)

```bash
# 1. Probe supported V8 flags on the current Node binary
node tools/phase26/profile_stages.mjs --probe-flags

# 2. Generate side-effect-free reverse symbol map
node tools/phase26/symbol_map.mjs \
  --generated <generated_project_dir> \
  --split <split_esm_dir> \
  --wasm /tmp/unwasm_p26/fixtures/duckdb-base.wasm \
  --out /tmp/symbol_map.json

# 3. Analyze V8 CPU profile + opt/deopt/GC logs
node tools/phase26/profile_stages.mjs \
  --profile <run.cpuprofile> \
  --generated <generated_project_dir> \
  --split <split_esm_dir> \
  --wasm /tmp/unwasm_p26/fixtures/duckdb-base.wasm \
  --opt-log <opt.log> \
  --deopt-log <deopt.log> \
  --gc-log <gc.log> \
  --format md \
  --out /tmp/profile_report.md
```
