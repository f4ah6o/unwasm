# Phase 23 Benchmarking & Profiling Tools

Reproducible performance engineering harness for **unwasm Phase 23** (DuckDB-Wasm, unkernel, SQLite, and core4/SIMD microkernels).

## Scripts

- `environment.mjs`: Collects OS, CPU, RAM, `/tmp` disk capacity, MoonBit/Node/Git versions, and SHA-256 digests of pinned fixtures.
- `profile.mjs`: Wraps `unwasm --profile-phases-out` with Python `resource.getrusage(RUSAGE_CHILDREN)` to capture wall/user/sys time, Peak RSS, generated file counts/bytes, per-phase timing, and top-20 slowest functions.
- `unkernel_probe.mjs`: Audits generated JS for zero `WebAssembly.*` / `.wasm` references, disables `globalThis.WebAssembly = undefined`, and probes unkernel boot stages U0–U4.
- `run.mjs`: Unified benchmark runner (`--mode smoke|full`, `--runs <N>`, `--fixtures-dir <dir>`, `--out <json>`). Unmeasured or disk-constrained runs emit `null` with an explicit `reason` rather than `0`.
- `compare.mjs`: Compares baseline and candidate JSON files and prints a Markdown delta table.
- `report.mjs`: Generates `docs/phase23/report.html` directly from measured JSON with zero external CDN dependencies.
- `regression.test.mjs`: Automated Phase 23 regression & correctness test suite (runs in CI `stable_check.yml`).

## Usage

```bash
# 1. Inspect host environment & fixture SHA-256 digests
node tools/phase23/environment.mjs --fixtures-dir /tmp/phase23-fixtures

# 2. Profile a single Wasm module's compiler phases
node tools/phase23/profile.mjs --wasm /tmp/phase23-fixtures/sqlite3.wasm --max-control-depth 1024

# 3. Run full benchmark suite (3 runs)
node tools/phase23/run.mjs --mode full --runs 3 --fixtures-dir /tmp/phase23-fixtures --out /tmp/p23-cand.json

# 4. Compare baseline vs candidate
node tools/phase23/compare.mjs --baseline /tmp/p23-base.json --candidate /tmp/p23-cand.json

# 5. Generate static HTML report (no external CDN)
node tools/phase23/report.mjs --in /tmp/p23-report-data.json --out docs/phase23/report.html

# 6. Run Phase 23 regression tests
node tools/phase23/regression.test.mjs
```
