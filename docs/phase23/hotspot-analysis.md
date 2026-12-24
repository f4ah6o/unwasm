# Phase 23 Hotspot Analysis

## Methodology

Rather than guessing bottlenecks, Phase 23 added an opt-in nanosecond-resolution phase profiler (`--profile-phases-out <path>`, schema `unwasm-phase23-compiler-profile-v1`) using C `clock_gettime(CLOCK_MONOTONIC)` via `w2m_now_ns()`. The profiler records:
- Module-level phase durations (`decode`, `validate_nesting`, `module_plan`, `validate_module`, `emit_rt`, `icall_promote`, `inline`, `ssa_build`, `ssa_verify`, `ssa_simplify`, `lower`, `print`, `chunk_finalize`, `boot_emit`, `data_bin`, `meta_json`).
- Aggregate IR and output counts (`defined_funcs`, `ssa_ops`, `ssa_values_pre`, `ssa_values_post`, `generated_func_src_bytes`).
- Top-20 slowest functions with per-phase breakdown and emitted byte size.

## Finding 1 — Quadratic `_w2m_mem_lim_*` Reload Explosion (Opt C1)

Inspecting the top-20 functions on `sqlite3.wasm` and `duckdb-base.wasm` revealed an extreme code-size pathology:
- On `sqlite3.wasm`, a single function **`f_715`** emitted **1,047,923 lines (46.16 MB)** of MoonBit source—41% of the entire SQLite package!
- On `duckdb-base.wasm`, total generated MoonBit source reached **2,320.6 MB (2.32 GiB)** across 453 files, inflating `chunk_finalize` (43.2 s), `print` (19.4 s), Peak RSS (1,318.6 MB), and downstream `moonc` memory/disk usage.

**Root cause** (`internal/moon_backend/simd_opt.mbt`): When a function contained both memory accesses with many distinct `(width, offset)` spans and many `call` / `call_indirect` / `memory.grow` sites (`may_grow == true`), `hoist_mem_bounds_checks` declared a mutable `let mut _w2m_mem_lim_<w>_<off>` variable for *every* distinct span and emitted an unconditional reload of *every* such variable after *every* call site—producing $O(\text{distinct\_spans} \times \text{call\_sites})$ statements.

**Fix**: Bound mutable hoisted limit variables when `may_grow == true` to functions with `span_list.length() <= 4`. Functions with `may_grow == false` (pure inner compute loops with no calls/grows) retain full immutable hoisting.

## Finding 2 — `ssa_simplify` Hash/String Allocation Overhead (Opt C4, C5, C6)

`ssa_simplify` was the #1 wall-time bottleneck across all three real-world modules:
- `duckdb-base.wasm`: **102,111.5 ms (41.1%)**
- `unkernel-up.wasm`: **28,494.6 ms (49.6%)**
- `sqlite3.wasm`: **5,612.0 ms (44.8%)**

Three concrete inefficiencies dominated `ssa_simplify`:
1. **Redundant `verify_func` calls (`pass.mbt`, `ssa_build.mbt`)**: `simplify_with_plans` re-ran full SSA verification on entry even though `ssa_build.mbt` had just verified the function, and re-ran exit verification even when no pass modified the IR.
2. **Heap string key allocation in CSE (`cse.mbt`) and `Map[Int, ...]` churn in `engine.mbt` / `dce.mbt`**: `cse.mbt` built a concatenated `String` key (`"bin:..."`, `"cmp:..."`) for every pure op across millions of SSA operations, and `RuleCtx.defs` / `dce_pass` used hash maps keyed by dense `0..next_value-1` Value IDs.
3. **Repeated `build_defs` across `r01..r05` (`engine.mbt`, `pass.mbt`) and `Map[Int, Int]` in `expr_plan.mbt`**: Each reduction rule `r01` through `r05` rebuilt `defs` from scratch even when the preceding rule made 0 edits, and `expr_plan.mbt` used hash maps for `uses`, `def_region`, `def_seq`, `inline_cost`, `inline_depth`, and `region_parent`.

## Finding 3 — `chunk_finalize` Double-Copy Comment Stripping & File Write Allocation (Opt C2, C3)

`chunk_finalize` consumed **43,240.3 ms (17.4%)** on DuckDB:
- `emitter_pkg.mbt` called `chunk_without_line_comments(code)` twice per chunk to check whether `memory_helpers` or `simd_helpers` were referenced, copying hundreds of megabytes of generated strings.
- `cmd/main/main.mbt` converted each UTF-16 MoonBit `String` to a heap `Array[Byte]` + `Bytes::from_array` before calling `w2m_file_write`.

## Finding 4 — Pure-JS Unchecked Memory Accesses & Atomic Views (Opt R1, R2, R3, R4)

In the Pure-JS generated runtime (`emitter_rt_js.mbt`, `emitter_rt_shared.mbt`):
- Every aligned `i32`/`f32`/`f64`/`i64`/`i16` load/store went through `DataView.prototype.get*/set*`, which is slower in V8 than indexed TypedArray access (`Int32Array[u >>> 2]`) on aligned offsets.
- Atomic operations allocated a fresh `new BigInt64Array(...)` / `new Int32Array(...)` on every single atomic instruction.
- Passive data segment initialization copied bytes in a MoonBit loop + `Bytes::from_array`.
- `tools/duckdb_legacy_eh/emscripten-core.mjs` allocated an array via `args.map(...)` on every host/export call.
