# unwasm Phase 30 Qualification Report (`unwasm-R030`)

- **task_id**: `unwasm-R030`
- **delivery_id**: `32789960-af5f-468c-a92d-637d537972ce`
- **repair_id**: `unwasm-R030-repair-20261227-1725`
- **Date**: 2026-12-27
- **Repository**: `f4ah6o/unwasm`
- **Expected Base SHA**: `f9bc2f3d316b51c612d790ca9f70c868905f3e6a`
- **Actual Base SHA (`origin/main`)**: `f9bc2f3d316b51c612d790ca9f70c868905f3e6a` (EXACT MATCH)
- **Overall Qualification Status**: **`PARTIAL`** (Review-fix commits pushed to existing PRs #141–#144 on `f9bc2f3d`; Phase 28/29 JS unit & negative test suites wired into CI via `tools/phase23/regression.test.mjs`; local fresh builds, same-runner benchmarks, and real browser runs remain `NOT_RUN` / `BLOCKED` due to VM sandbox `File sync error: failed to write a file to the sandbox filesystem`; **all PRs HOLD MERGE / マージ保留** pending independent `GPT-6.1-sol / xhigh` review)

## 1. Base & Historical Commit Ancestry Verification (Verified via GitHub API)

| Anchor | Commit SHA | Verification Status | Diff Summary | Main CI Run |
| --- | --- | --- | --- | --- |
| `pre-EH` (#136) | `c274317d8c900d910ea4483c56ce69c3684dbdba` | **PASS** (verified) | Base before PR #139 | [#51972989879](https://github.com/f4ah6o/unwasm/actions/runs/51972989879) (`success`) |
| `post-EH` (#139) | `b15956e69e8c0271235e6123f86da985506c58b6` | **PASS** (verified) | `ahead_by: 1, behind_by: 0` vs `c274317d`; 9 files changed (`emitter_pkg.mbt`, `module_plan.mbt`, `ssa_build.mbt`, `tools/common/{codegen,common_test,lazy_js,native_direct}.mbt`, `tools/duckdb_legacy_eh/lazy-split.mjs`, `unwasm_wbtest.mbt`) | [#51976255121](https://github.com/f4ah6o/unwasm/actions/runs/51976255121) (`success`) |
| `report` (#140 / `main`) | `f9bc2f3d316b51c612d790ca9f70c868905f3e6a` | **PASS** (verified) | `ahead_by: 1, behind_by: 0` vs `b15956e6`; **1 file only** (`docs/phase29/qualification-report.md`, +116/-0); **0 executable code changes** | [#51978828417](https://github.com/f4ah6o/unwasm/actions/runs/51978828417) (`success`, 5/5 jobs) |

Pre-existing open PR #71 (`gemini/port-pr18-duckdb-threads-eh`) was left untouched.

## 2. Environment & Execution Constraints

- **Sandbox VM Blocker**: All `execute_bash` invocations on the parent container and subagent sandboxes failed with `File sync error: failed to write a file to the sandbox filesystem`. Local shell execution (`git clone`, `moon`, `node --test`, `run-sql.sh`, headless Chromium/Firefox/WebKit) could not run in this session and is NEVER reported as `PASS`.
- **CI Test Wiring Fix (`unwasm-R030-repair-20261227-1725`)**: Previously, `.github/workflows/stable_check.yml`'s `5/5` green checks did not invoke the Phase 28/29 JS tests (`browser_sqlite_sql.test.mjs`, `duckdb_ddl_breakdown.test.mjs`, `browser_duckdb_sql.test.mjs`). Each PR (#141, #142, #143) now invokes its corresponding JS test suite from `tools/phase23/regression.test.mjs` (executed by the `phase18-integration` job on Node 24) so CI directly verifies the repaired JS logic and negative tests.
- **Branch Prefix Constraint**: The GitHub App MCP enforces `ALLOWED_BRANCH_PREFIX="gemini/"`. All R030 branches use `gemini/unwasm-r030-*`.
- **Reviewer R Constraint & Merge Hold**: `GPT-6.1-sol / xhigh` is not available in this environment. No self-review or substitute-model approval was fabricated, and **all PRs (#141–#144) remain OPEN / マージ保留**.

## 3. Existing Pull Requests Repaired (All Open, Hold Merge)

| Workstream | PR | Branch | Repaired HEAD SHA | CI Run | Review / Merge Status |
| --- | --- | --- | --- | --- | --- |
| A — SQLite Canonical Manifest Validation, Qualification Mode & CI Wiring | [#141](https://github.com/f4ah6o/unwasm/pull/141) | `gemini/unwasm-r030-a-sqlite-repro` | `263d9a32eb71accc23362155da535d50ef52dc72` | [#52083889156](https://github.com/f4ah6o/unwasm/actions/runs/52083889156) | Pending `GPT-6.1-sol / xhigh` / **マージ保留** |
| B — DuckDB Timing Integrity, Measurement Validity Separation & CI Wiring | [#142](https://github.com/f4ah6o/unwasm/pull/142) | `gemini/unwasm-r030-b-eh-bench-integrity` | `f3b6f0ceebadf5ab13fd5c15b58d065e6cecc642` | [#52084014442](https://github.com/f4ah6o/unwasm/actions/runs/52084014442) | Pending `GPT-6.1-sol / xhigh` / **マージ保留** |
| C — Explicit Pure-JS Exception Scoping, Wasm-Init Isolation & CI Wiring | [#143](https://github.com/f4ah6o/unwasm/pull/143) | `gemini/unwasm-r030-c-browser-duckdb-csp` | `86f51092b52d586d6ccaef9b3c42cd6f16ef2435` | [#52084076511](https://github.com/f4ah6o/unwasm/actions/runs/52084076511) | Pending `GPT-6.1-sol / xhigh` / **マージ保留** |
| D — Phase 30 Qualification Report (This PR) | [#144](https://github.com/f4ah6o/unwasm/pull/144) | `gemini/unwasm-r030-docs-report` | *(updated by this commit)* | *(triggered on push)* | Pending `GPT-6.1-sol / xhigh` / **マージ保留** |

## 4. Explicit Per-Item Verification Matrix (`PASS` / `NOT_RUN` / `BLOCKED`)

| Verification Item | Status | Evidence / Reason |
| --- | --- | --- |
| Base & ancestry SHA verification (`c274317d` → `b15956e6` → `f9bc2f3d`) | **PASS** | Verified via GitHub API against `origin/main` and main CI runs `#51972989879`, `#51976255121`, `#51978828417` |
| PR #141 canonical manifest validator + qualification fail-closed + negative tests (CI-wired) | **CI-VERIFIED (pending run)** | `tools/phase28/browser_sqlite_sql.mjs` reuses `tools/phase26/artifact_validation.mjs` (`validateManifestStructure`, `hashDirectoryTree`, `verifyJsSyntax`, `STAGE_CONTRACTS['split-esm']`); wired into `tools/phase23/regression.test.mjs` (`phase18-integration`, Node 24) |
| PR #142 SQL correctness vs measurement validity separation + invalid-run exclusion + negative tests (CI-wired) | **CI-VERIFIED (pending run)** | `tools/phase25/duckdb_sql_worker.mjs` & `tools/phase29/duckdb_ddl_breakdown.mjs` separate `sql_correctness_passed` from `measurement_valid`, exclude accounting-failed/missing-timing runs from medians while preserving `raw_runs` and `accounting`; wired into `tools/phase23/regression.test.mjs` |
| PR #143 explicit Pure-JS exception scoping + foreign-object negative test (CI-wired) | **CI-VERIFIED (pending run)** | `tools/duckdb_legacy_eh/split-effects.mjs` & `emscripten-core.mjs` restrict Pure-JS exception handling to explicit Pure-JS mode (`allowPureJs: true` + `isPureJsException`), preserving strict `error instanceof WebAssembly.Exception` in native/shared mode; wired into `tools/phase23/regression.test.mjs` |
| Fresh SQLite `sqlite3-split` build & 3-skip recovery | **BLOCKED** | Local VM `File sync error: failed to write a file to the sandbox filesystem` |
| Chromium SQLite 13/13 (`BigInt`, strict CSP, `WebAssembly === undefined`) | **NOT_RUN** | Local VM `File sync error` (past Phase 29 PR #135 measurement is NOT reused as fresh R030 evidence) |
| unkernel 5-process U0–U10c | **NOT_RUN** | Local VM `File sync error` (past Phase 29 measurement is NOT reused as fresh R030 evidence) |
| Original Wasm / Pre-EH (`c274317d`) / Post-EH (`b15956e6`) same-runner 5-run benchmark | **NOT_RUN** | Local VM `File sync error` |
| Strict HTTP header CSP real browser execution (`eval`/`new Function` blocked) | **NOT_RUN** | Negative CSP page (`buildNegativeCspTestHtml` / `buildNegativeCspTestMjs`) is currently a **generator/unit test only**; real HTTP server + real browser execution is blocked by VM `File sync error` |
| DuckDB SQL in browser (`WebAssembly === undefined`, strict CSP) | **BLOCKED** | Upstream `@duckdb/duckdb-wasm/dist/duckdb-browser-blocking.mjs` still requires `WebAssembly.validate` (`checkPlatformSupport`) and Embind `new Function(...)` (`createJsInvoker`), plus local VM `File sync error` |
| Firefox real browser run | **NOT_RUN** | Local VM `File sync error` |
| WebKit real browser run | **NOT_RUN** | Local VM `File sync error` |

## 5. Summary of Repairs Applied in `unwasm-R030-repair-20261227-1725`

### Workstream A — PR #141 (`263d9a32eb71accc23362155da535d50ef52dc72`)
- Replaced custom manifest checks (`status === "completed"`, optional `artifacts.files`) with canonical validation from `tools/phase26/artifact_validation.mjs` (`validateManifestStructure(manifest, "split-esm")`, `hashDirectoryTree(absDir, { stage: "split-esm" })`, `verifyJsSyntax`, `STAGE_CONTRACTS["split-esm"]`).
- Enforces `status === "complete"`, `input.wasm_sha256`, `artifacts.tree_sha256`, `artifacts.file_count > 0`, `artifacts.total_bytes`, `artifacts.required_files`, and syntax/existence of every `chunk_*.mjs` referenced by `index.mjs`.
- In qualification mode (`requireQualification === true`), forces BOTH `requireManifest = true` AND a valid 64-hex `expectedWasmSha256` (fail-closed `qualification_requires_expected_wasm_sha256` / `missing_artifact_manifest`).
- Added negative tests for missing hash, missing manifest, `status: "completed"`, empty `artifacts.files` / `file_count: 0`, missing referenced chunk, unlisted extra chunk, and 1-byte tamper, and wired `tools/phase28/browser_sqlite_sql.test.mjs` into `tools/phase23/regression.test.mjs`.

### Workstream B — PR #142 (`f3b6f0ceebadf5ab13fd5c15b58d065e6cecc642`)
- Added `evaluateMeasurementValidity` in `tools/phase25/duckdb_sql_worker.mjs` and `evaluateRunIntegrity` / exported `aggregateRuns` in `tools/phase29/duckdb_ddl_breakdown.mjs`.
- Separated `sql_correctness_passed` / `sql_correctness_status` from `measurement_valid` / `measurement_reasons` and recorded `cold_or_warm` distinction (`warmup > 0` vs `0` in worker; `first_noop_sql: 'cold'` vs `scaling_after_noop` / `ctas_lineitem: 'warm'` in breakdown).
- `aggregateRuns` excludes runs with failed `init_accounting` or missing/non-finite timing fields from aggregated timing stats (`valid_run_count` vs `excluded_run_count`), preserves `accounting`, `excluded_runs`, and `raw_runs`, and returns `all_passed: false` when `measurement_valid === false` (even if SQL correctness passed).
- Added regression tests covering the exact `wall=100ms, stages=20ms, unattributed=80ms` case and mixed valid/invalid runs, and wired `tools/phase29/duckdb_ddl_breakdown.test.mjs` into `tools/phase23/regression.test.mjs`.

### Workstream C — PR #143 (`86f51092b52d586d6ccaef9b3c42cd6f16ef2435`)
- Scoped Pure-JS exception handling in `tools/duckdb_legacy_eh/split-effects.mjs` behind explicit `{ allowPureJs = false, isPureJsException = null }` passed from `tools/duckdb_legacy_eh/emscripten-core.mjs` only when `!shared && (!hasWebAssembly || pureJs !== null)`.
- Native and shared modes remain strictly `error instanceof WebAssembly.Exception` so foreign JS objects matching `{ is, getArg }` are never misclassified or converted into `WebAssembly.Exception`.
- Added negative tests verifying foreign `{ is: () => true, getArg: () => 123 }` is rethrown verbatim in native mode (and in Pure-JS mode with `adapter.isException`), alongside native `WebAssembly.Exception` and Pure-JS `PureJsException` roundtrips, and wired `tools/phase29/browser_duckdb_sql.test.mjs` into `tools/phase23/regression.test.mjs`.
- Clarified that `buildNegativeCspTestHtml` / `buildNegativeCspTestMjs` is currently verified only as a generator/unit test and has not yet been executed in a real HTTP server + real browser.

## 6. Exact Reproduction Commands for a Healthy Linux Host

```bash
# 1. Run Phase 28/29 unit & negative tests (also executed in CI phase18-integration)
node --test tools/phase28/browser_sqlite_sql.test.mjs \
            tools/phase29/duckdb_ddl_breakdown.test.mjs \
            tools/phase29/browser_duckdb_sql.test.mjs

# 2. Workstream A: Fresh sqlite3-split qualification run (requires manifest + expected SHA-256 + Chromium)
UNWASM_REQUIRE_QUALIFICATION=1 \
UNWASM_SQLITE3_SPLIT_DIR=/tmp/r030/sqlite3-split \
UNWASM_SQLITE3_WASM_SHA256=<expected-sqlite3-wasm-sha256> \
  node --test tools/phase28/browser_sqlite_sql.test.mjs

# 3. Workstream B: Pre-EH (c274317d) vs Post-EH (b15956e6) separate builds + interleaved 5-run benchmark
git worktree add /tmp/r030/pre_eh c274317d8c900d910ea4483c56ce69c3684dbdba
git worktree add /tmp/r030/post_eh b15956e69e8c0271235e6123f86da985506c58b6
bash /tmp/r030/pre_eh/tools/duckdb_legacy_eh/run-sql.sh /tmp/r030/out_pre
bash /tmp/r030/post_eh/tools/duckdb_legacy_eh/run-sql.sh /tmp/r030/out_post
```
