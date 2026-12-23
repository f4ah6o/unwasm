# Phase 20 real-world benchmark runners

All binaries are cached outside the repository (default
`.local/phase20-a/fixtures`) and verified against pinned SHA-256 values in
`fixtures.mjs`. Raw results are written under `.local/phase20-a/`.

## Fixtures

```sh
node tools/phase20/fixtures.mjs fetch          # download + verify
node tools/phase20/fixtures.mjs verify         # offline re-check
node tools/phase20/fixtures.mjs manifest       # versions, licenses, hashes
```

| fixture | package / version | license | bytes | SHA-256 |
|---|---|---|---:|---|
| `duckdb-base` | `@duckdb/duckdb-wasm@1.33.1-dev128.0` `dist/duckdb-base.wasm` | MIT | 33,733,211 | `76be1121…fabe89119` |
| `duckdb-threads` | same package, `dist/duckdb-threads.wasm` | MIT | 33,748,435 | `a5d97cd3…c663facee3` |
| `sqlite3` | `@sqlite.org/sqlite-wasm@3.55.0-build1` `dist/sqlite3.wasm` | Apache-2.0 package / SQLite public domain | 909,466 | `179b9ead…88ecdb3b5` |
| `unkernel-up` | `pithings/unkernel` release `v0.3.0-261211-8c60aa6` | GPL-2.0-or-later (bundled Linux/BusyBox GPL-2.0) | 11,081,691 | `00c447f7…98e084b69` |

## DuckDB-Wasm base (SQL correctness + timing)

```sh
node tools/phase20/duckdb.mjs --work-dir .local/phase20-a/duckdb \
  --iters 10 --warmup 1 --profile
```

Stages: pinned fixture verify → npm host install (`duckdb-node-blocking.cjs`,
`apache-arrow@17.0.0`) → `cmd/main` release transpile (`/usr/bin/time -l`) →
`moon build --target js --release` → unmodified `tools/build_split_js` →
fresh-process SQL workload with JS oracle checks → artifact gzip/brotli sizes
→ optional Node CPU profile. Use `--reuse-generated` / `--reuse-split` to
iterate without repeating the slow stages.

`duckdb_sql_workload.mjs` contains the SQL: `SELECT 42`, SUM/COUNT/AVG,
GROUP BY (with NULL), ORDER BY, hash join, integer aggregate over 100k rows,
BIGINT arithmetic, string filter, and TPC-H Q1/Q6 query text over a
deterministic synthetic `lineitem` table (20,000 rows). `INSTALL tpch` is
attempted and recorded as unsupported when the base bundle cannot load it.

## unkernel

```sh
node tools/phase20/unkernel.mjs --out-dir .local/phase20-a/unkernel
# optional converted boot when an initrd is available:
node tools/phase20/unkernel.mjs --initrd /path/to/initrd.bin

# reference only: ORIGINAL upstream unkernel.wasm via the official Node SDK
node tools/phase20/unkernel_original.mjs .local/phase20-a/unkernel-original \
  .local/phase20-a/unkernel-original/original_results.json --samples 3
```

The upstream release does not ship `initrd.bin`, which
`examples/unkernel_boot` needs to reach a shell, so the converted boot lane is
recorded as `not_run` unless `--initrd` is supplied.

## Synthetic suite (core4, SIMD K1–K4, hash_mix)

```sh
node tools/phase20/synthetic.mjs --out-dir .local/phase20-a/synthetic \
  --sets 3 --warmup 5 --iters 10 --profile
```

- core4 + K1–K4: invokes the existing `tools/perf_compare/run.mjs`
  (`--no-baseline --suite all --target both --js-modes bundle`), unmodified.
- `hash_mix.wat`: i64 multiply/xor/add wrapped to i32 every iteration;
  compares default vs `--ssa-simplify=all,loop-guard,loop-unroll-adaptive,demand-i64`
  on the wasm and unminified JS-bundle targets, with optional CPU profiles.

## Generic transpile/size probe

```sh
node tools/phase20/transpile_probe.mjs sqlite3 --build-js
node tools/phase20/transpile_probe.mjs duckdb-threads
```

## Tests

```sh
node --test tools/phase20/phase20.test.mjs
```
