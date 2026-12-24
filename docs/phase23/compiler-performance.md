# Phase 23 — Compiler Performance Engineering

## Opt-in Phase Profiler & Control Depth

- `phase_profile.mbt`: Defines `PhaseProfile`, monotonic nanosecond timers (`w2m_now_ns()` in `cmd/main/ffi.c`), per-function top-20 tracking, and JSON serialization (`unwasm-phase23-compiler-profile-v1`). When `--profile-phases` / `--profile-phases-out` is not passed, `prof` is `None` and zero timers or allocations run.
- `--max-control-depth <n>` (`cmd/main/main.mbt`, `ssa_validate.mbt`): Preserves `MAX_CONTROL_NESTING_DEPTH = 256` by default while allowing large real-world modules (`unkernel-up.wasm`, `sqlite3.wasm`) to opt into deeper nesting.

## Compiler Optimizations (Opt C1–C6)

### Opt C1 — Bounded Mutable `_w2m_mem_lim_*` Hoisting (`internal/moon_backend/simd_opt.mbt`)
- **Problem**: When `may_grow == true` (function contains calls or `memory.grow`), `hoist_mem_bounds_checks` hoisted every distinct `(width, offset)` span as a mutable variable and reloaded all of them after every call site, causing $O(\text{distinct\_spans} \times \text{call\_sites})$ code explosion (e.g., SQLite `f_715` grew to 1,047,923 lines / 46.16 MB; DuckDB grew to 2.32 GiB).
- **Change**: Limit mutable hoisting when `may_grow == true` to `span_list.length() <= 4`. Pure functions (`may_grow == false`) retain full immutable hoisting.
- **Measured Effect**:
  - `sqlite3.wasm`: generated size `112.9 MB → 32.2 MB` (**-71.5%**), Peak RSS `338.6 MB → 111.0 MB` (**-67.2%**), wall time `12,888.2 ms → 10,101.4 ms` (**-21.6%**).
  - `unkernel-up.wasm`: generated size `269.9 MB → 200.0 MB` (**-25.9%**), wall time `58,982.7 ms → 54,887.2 ms` (**-6.9%**).
  - `duckdb-base.wasm`: generated size `2,320.6 MB → 978.4 MB` (**-57.8%**, -1.34 GiB).

### Opt C2 — Streaming C UTF-8 File Writer (`cmd/main/ffi.c`, `cmd/main/main.mbt`)
- **Problem**: Writing each generated `.mbt` file allocated an intermediate `Array[Byte]` + `Bytes::from_array` per flush.
- **Change**: Added `w2m_file_write_str` in `cmd/main/ffi.c` that streams UTF-16 code units directly into a 64 KiB stack buffer as UTF-8 and calls `fwrite`.

### Opt C3 — Zero-Copy Non-Comment Substring Scanner (`emitter_pkg.mbt`)
- **Problem**: `chunk_finalize` ran `chunk_without_line_comments(code)` twice per chunk to test for helper usage, duplicating hundreds of MB of strings.
- **Change**: Replaced with `chunk_has_noncomment_substr(code, needle)`, scanning line-by-line up to `//` with zero heap allocation.

### Opt C4 — Elide Redundant Entry/Unchanged SSA Verify (`internal/ssa_pass/pass.mbt`, `ssa_build.mbt`)
- **Problem**: `simplify_with_plans` re-verified freshly built & verified SSA IR on entry and re-verified on exit even when `total_applied == 0`.
- **Change**: Added `already_verified~ : Bool = false` parameter. Entry verify is skipped when the caller already verified; exit verify is skipped only when `total_applied == 0`. `--verify-each-pass` and exit verify after any mutation remain intact.
- **Measured Effect (cumulative C1–C4)**: `sqlite3` `10,101.4 → 9,429.5 ms` (-26.8% vs baseline); `unkernel` `54,887.2 → 50,531.4 ms` (-14.3% vs baseline).

### Opt C5 — Dense `FixedArray` Dataflow Tables & Structural `CseKey` (`internal/ssa_pass/{engine,dce,cse}.mbt`)
- **Problem**: `cse.mbt` allocated millions of heap strings for expression keys; `engine.mbt` and `dce.mbt` used `Map[Int, ...]` keyed by dense SSA Value IDs `0..next_value-1`.
- **Change**: Replaced string keys in `cse.mbt` with a structural `#derive(Eq, Hash) enum CseKey`; replaced `Map[Int, ...]` with `FixedArray` in `RuleCtx.defs`, `remove_dead`, and `dce_pass`; added `has_drop_region` fast path and `RuleCtx::new_without_defs`.
- **Measured Effect (cumulative C1–C5)**: `sqlite3` `9,429.5 → 8,686.4 ms` (-32.6% vs baseline); `unkernel` `ssa_simplify` `24,177.4 → 20,721.8 ms`.

### Opt C6 — Shared `cached_defs` Across `r01..r05` & Dense `expr_plan.mbt` (`internal/ssa_pass/{engine,pass,expr_plan}.mbt`)
- **Problem**: `r01..r05` rebuilt `defs` on every pass even when the prior rule applied 0 rewrites; `expr_plan.mbt` used `Map[Int, Int]` for per-value metadata.
- **Change**: Shared `cached_defs : FixedArray[@ssa.Op?]?` across `r01..r05` (invalidating only when `applied > 0`) and converted `uses`, `def_region`, `def_seq`, `inline_cost`, `inline_depth`, `region_parent` to dense `FixedArray`s.
- **Measured Effect (cumulative C1–C6)**:
  - `sqlite3`: `8,686.4 → 6,844.7 ms` (3-run median, **-46.9%** vs baseline), `ssa_simplify` **-64.6%**.
  - `unkernel`: `49,934.1 → 39,762.4 ms` (3-run median, **-32.6%** vs baseline), `ssa_simplify` **-60.9%**.
  - `duckdb`: `260,296.8 → 148,549.3 ms` (**-42.9%** vs baseline), `ssa_simplify` **-62.9%**.
