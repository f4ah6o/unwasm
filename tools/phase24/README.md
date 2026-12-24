# Phase 24 Tools

- `duckdb_bench.mjs`: Unified D0–D8 milestone harness for DuckDB-Wasm with `statfsSync` disk preflight check and full artifact sizing (`moonbit_source`, `raw_js`, `split_js`, `minified_js`, `gzip`, `brotli`, `external_data`, `total_distribution`). Missing/unexecuted measurements are emitted as `null` with explicit reasons.

```bash
node tools/phase24/duckdb_bench.mjs --wasm /path/to/duckdb-base.wasm --work-dir /dev/shm --min-free-gb 1.0
```
