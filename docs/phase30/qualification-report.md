# unwasm Phase 30 Qualification Report (`unwasm-R030`)

- **task_id**: `unwasm-R030`
- **delivery_id**: `32789960-af5f-468c-a92d-637d537972ce`
- **Date**: 2026-12-27
- **Repository**: `f4ah6o/unwasm`
- **Expected Base SHA**: `f9bc2f3d316b51c612d790ca9f70c868905f3e6a`
- **Actual Base SHA (`origin/main`)**: `f9bc2f3d316b51c612d790ca9f70c868905f3e6a` (EXACT MATCH)
- **Overall Qualification Status**: **`PARTIAL`** (Code patches & PRs #141–#143 created on `f9bc2f3d`; local fresh builds/benchmarks/Chromium runs `BLOCKED` by VM sandbox `File sync error: failed to write a file to the sandbox filesystem`; all PRs **HOLD MERGE / マージ保留** pending independent review by `GPT-6.1-sol / xhigh` per §6.3)

## 1. Base & Historical Commit Ancestry Verification (Freshly Verified via GitHub API)

| Anchor | Commit SHA | Verification Status | Diff Summary | Main CI Run |
| --- | --- | --- | --- | --- |
| `pre-EH` (#136) | `c274317d8c900d910ea4483c56ce69c3684dbdba` | **PASS** (verified) | Base before PR #139 | [#51972989879](https://github.com/f4ah6o/unwasm/actions/runs/51972989879) (`success`) |
| `post-EH` (#139) | `b15956e69e8c0271235e6123f86da985506c58b6` | **PASS** (verified) | `ahead_by: 1, behind_by: 0` vs `c274317d`; 9 files changed (`emitter_pkg.mbt`, `module_plan.mbt`, `ssa_build.mbt`, `tools/common/{codegen,common_test,lazy_js,native_direct}.mbt`, `tools/duckdb_legacy_eh/lazy-split.mjs`, `unwasm_wbtest.mbt`) | [#51976255121](https://github.com/f4ah6o/unwasm/actions/runs/51976255121) (`success`) |
| `report` (#140 / `main`) | `f9bc2f3d316b51c612d790ca9f70c868905f3e6a` | **PASS** (verified) | `ahead_by: 1, behind_by: 0` vs `b15956e6`; **1 file only** (`docs/phase29/qualification-report.md`, +116/-0); **0 executable code changes** | [#51978828417](https://github.com/f4ah6o/unwasm/actions/runs/51978828417) (`success`, 5/5 jobs) |

Open pre-existing PR #71 (`gemini/port-pr18-duckdb-threads-eh`) was left untouched.

## 2. Environment & Execution Constraints

- **Sandbox VM Blocker**: All `execute_bash` invocations on the parent container and all three isolated subagent sandboxes failed with `File sync error: failed to write a file to the sandbox filesystem` (0 available disk space on `/working_dir`). Consequently, local shell execution (`git clone`, `moon`, `node --test`, `run-sql.sh`, headless Chromium) could not run in this session.
- **Branch Prefix Constraint**: The GitHub App MCP enforces `ALLOWED_BRANCH_PREFIX="gemini/"` and rejected `meatproxy/unwasm-R030/*`. All R030 branches therefore use `gemini/unwasm-r030-*`, while every PR body contains `<!-- meatproxy:task_id=unwasm-R030 -->`.
- **Reviewer R Constraint (§6.3)**: `GPT-6.1-sol / xhigh` is not available in this environment. Per §6.3, no self-review or substitute-model approval was fabricated and **no PR was merged (`マージ保留`)**.

## 3. Pull Requests Created (All Open, Hold Merge Pending `GPT-6.1-sol / xhigh`)

| Workstream | PR | Branch | HEAD SHA | Review | Merge Status |
| --- | --- | --- | --- | --- | --- |
| A — SQLite Artifact Validation & Qualification Mode | [#141](https://github.com/f4ah6o/unwasm/pull/141) | `gemini/unwasm-r030-a-sqlite-repro` | `760c81e7d9d6f0e207e023864383af0d003af117` | Pending `GPT-6.1-sol / xhigh` | **マージ保留** |
| B — DuckDB Timing Integrity (`get_version_ms` & Accounting) | [#142](https://github.com/f4ah6o/unwasm/pull/142) | `gemini/unwasm-r030-b-eh-bench-integrity` | `06416345211d751f0697e1c556e92b99c60fc8e8` | Pending `GPT-6.1-sol / xhigh` | **マージ保留** |
| C — Non-Shared DuckDB Wasm-Init Isolation & Negative CSP Page | [#143](https://github.com/f4ah6o/unwasm/pull/143) | `gemini/unwasm-r030-c-browser-duckdb-csp` | `6edf0bcd9769335bd77608f3ecd848a781b3e9b4` | Pending `GPT-6.1-sol / xhigh` | **マージ保留** |

## 4. Workstream Breakdown & Verification Matrix

### Workstream A — Reproducible Build & Recovery (`PARTIAL` / Local Execution `BLOCKED`)
- **Pinned CI / Toolchain Spec (Verified from `.github/workflows/stable_check.yml` & `tools/duckdb_legacy_eh/run-sql.sh`)**:
  - `ubuntu-latest`, Node `24`, `wasm-tools` `1.264.0`, MoonBit `0.1.20261207|0.1.20261218`, `z3-solver==5.5.0.0` (`>= 49` goals), `wabt` `1.0.42`, `WASM_SPEC_TAG=wg-2.0`.
  - `@duckdb/duckdb-wasm@1.33.1-dev128.0` (SHA-512 base64 `XiDStGvwCWes6WOrHwfXQhB2as83hSvqk372GaYaYbTezH+X1Yr7TfSBJBh02MXKbGoLP8bFqhtP/868x52CGQ==`), `apache-arrow@17.0.0`, `duckdb-base.wasm` SHA-256 `76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119`.
- **Implemented in PR #141**:
  - `validateSqliteSplitArtifact` in `tools/phase28/browser_sqlite_sql.mjs` rejects missing dirs, missing `index.mjs`/`w2m_meta.json`, stale `wasm_sha256`, incomplete manifests, and 1-byte tampered artifacts.
  - Removed silent default to `/tmp/unwasm_p28/tmp_f/sqlite3-split` in `browser_sqlite_sql.mjs` & `browser_sqlite_sql.test.mjs`; separated dev-mode `SKIP` from `UNWASM_REQUIRE_QUALIFICATION=1` / `--require-qualification` mandatory `FAIL`.
- **Fresh Local Re-Verification Status**:
  - Fresh `sqlite3-split` build into empty dir: **BLOCKED** (VM `File sync error`).
  - 48-test Node suite (3 SKIP recovery): **NOT_RUN** locally (VM `File sync error`).
  - Chromium SQLite 13/13 (`BigInt`, strict CSP, `WebAssembly === undefined`): **NOT_RUN** in R030 (past Phase 29 PR #135 measurement: `13/13 PASS`, `732 ms` — not reused as fresh R030 evidence).
  - unkernel 5-process U0–U10c: **NOT_RUN** in R030 (past Phase 29 measurement: `5/5 PASS`, median `47.47 s` — not reused as fresh R030 evidence).

### Workstream B — Pre-EH vs Post-EH DuckDB Real Measurement (`PARTIAL` / Benchmark `BLOCKED`)
- **Implemented in PR #142**:
  - `computeTimingAccounting` in `tools/phase25/duckdb_sql_worker.mjs` (re-exported by `tools/phase29/duckdb_ddl_breakdown.mjs`) explicitly detects double-counting (`sum > wall + tol`) and unattributed gaps (`wall - sum > tol`).
  - Independently times `get_version_ms` around `db.getVersion()` (without removing `getVersion()`), preserves `init_total_ms` verbatim, adds `init_with_version_ms`, `wall_start_to_connect_ms`, `wall_start_to_first_sql_ms`, and separates `total_warmup_ms` and `total_verify_ms`.
- **Original Wasm vs Pre-EH (`c274317d`) vs Post-EH (`b15956e6`) Interleaved 5-Run Comparison**:

| Metric | Original Wasm (R030 fresh) | Pre-EH `c274317d` (R030 fresh) | Post-EH `b15956e6` (R030 fresh) | Status |
| --- | --- | --- | --- | --- |
| `init_total_ms` / `get_version_ms` / `wall_start_to_connect_ms` | `NOT_RUN` | `NOT_RUN` | `NOT_RUN` | **BLOCKED** (VM `File sync error`) |
| `ddl_load_ms` (`LINEITEM_DDL`, `range(20000)`) | `NOT_RUN` | `NOT_RUN` | `NOT_RUN` | **BLOCKED** (VM `File sync error`) |
| 10 SQL queries (`total_sql_ms`, per-SQL, oracle 10/10) | `NOT_RUN` | `NOT_RUN` | `NOT_RUN` | **BLOCKED** (VM `File sync error`) |
| RSS / JS Heap | `NOT_RUN` | `NOT_RUN` | `NOT_RUN` | **BLOCKED** (VM `File sync error`) |

*(Note: Past Phase 29 Original Wasm baseline on Node `v18.20.4` was `module_require=179.18 ms`, `runtime_init=2162.14 ms`, `get_version=120.87 ms`, `connect=0.31 ms`, `ctas_lineitem(20k)=50.11 ms`; it is NOT mixed into fresh R030 cells.)*

### Workstream C — Chromium strict CSP DuckDB SQL (`PARTIAL` / Browser Run `BLOCKED`)
- **Exact First Failure Verified from Source (`f9bc2f3d`)**:
  - `tools/duckdb_legacy_eh/emscripten-core.mjs:10` executed eager top-level `const sharedMemoryMaxCheckModule = new WebAssembly.Module(...)`, crashing immediately at ESM import time when `globalThis.WebAssembly === undefined`, even for non-shared DuckDB base.
  - `tools/duckdb_legacy_eh/emscripten-core.mjs:112` executed eager `new WebAssembly.Module(metadataBytes)` and `WebAssembly.Memory`/`WebAssembly.Tag` inside `makeDuckDbEngine`.
  - `tools/duckdb_legacy_eh/split-effects.mjs:16,32` referenced `WebAssembly.Exception` unconditionally.
- **Implemented in PR #143**:
  - Lazy-initialized `sharedMemoryMaxCheckModule` inside `getSharedMemoryMaxCheckModule()` (shared mode only); guarded `metadataOnly` and added optional `pureJs` adapter (`createMemory`, `createTag`, `createException`) in `emscripten-core.mjs` while keeping `shared === true` fail-closed on native `WebAssembly`.
  - Guarded `WebAssembly.Exception` in `split-effects.mjs` to support `PureJsException` without fake `globalThis.WebAssembly` shims.
  - Added separate negative CSP test page (`buildNegativeCspTestHtml` / `buildNegativeCspTestMjs`) proving `eval()` and `new Function()` are blocked under `default-src 'self'; script-src 'self'; connect-src 'self'`.
- **Remaining Blocker (Honest Status: `BLOCKED`)**:
  - Even after `emscripten-core.mjs` / `split-effects.mjs` isolation, upstream `@duckdb/duckdb-wasm/dist/duckdb-browser-blocking.mjs` still blocks under `WebAssembly === undefined` and strict CSP at `checkPlatformSupport()` (`WebAssembly.validate`) and Embind `createJsInvoker` (`new Function(...)`).
  - Live headless Chromium / Firefox / WebKit execution in R030: **NOT_RUN / BLOCKED** (VM `File sync error`).

## 5. Exact Reproduction Commands for a Healthy Linux Host

```bash
# 1. Workstream A: Fresh sqlite3-split build & qualification test
UNWASM_REQUIRE_QUALIFICATION=1 UNWASM_SQLITE3_SPLIT_DIR=/tmp/r030/sqlite3-split \
  node --test tools/phase28/browser_sqlite_sql.test.mjs \
              tools/phase29/duckdb_ddl_breakdown.test.mjs \
              tools/phase29/browser_duckdb_sql.test.mjs \
              tools/phase26/unkernel_lifecycle.test.mjs

# 2. Workstream B: Pre-EH (c274317d) vs Post-EH (b15956e6) separate builds + interleaved 5-run benchmark
git worktree add /tmp/r030/pre_eh c274317d8c900d910ea4483c56ce69c3684dbdba
git worktree add /tmp/r030/post_eh b15956e69e8c0271235e6123f86da985506c58b6
bash /tmp/r030/pre_eh/tools/duckdb_legacy_eh/run-sql.sh /tmp/r030/out_pre
bash /tmp/r030/post_eh/tools/duckdb_legacy_eh/run-sql.sh /tmp/r030/out_post
# Then invoke tools/phase25/duckdb_sql_worker.mjs (from PR #142) interleaved 5x: wasm, pre, post.
```
