#!/usr/bin/env node
/**
 * Phase 25 DuckDB-Wasm End-to-End SQL Worker.
 *
 * Executes milestones D3-D8 in either:
 *   --mode wasm       (Original DuckDB-Wasm oracle)
 *   --mode generated  (unwasm transpiled MoonBit JS via emscripten-host.mjs)
 *
 * Records separated startup/init timings, DDL load timing, per-query SQL
 * execution & fetch timings, Arrow schema/types, row counts, memory usage
 * (RSS + JS heap), and verifies results against an optional --oracle-json.
 */
import { createRequire } from 'node:module'
import { readFileSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { performance } from 'node:perf_hooks'

function parseArgs(argv) {
  const opts = {
    mode: null,
    wasm: null,
    generated: null,
    split: null,
    pkgDir: null,
    out: null,
    oracleJson: null,
    iters: 1,
    warmup: 0,
    only: null,
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--mode') opts.mode = argv[++i]
    else if (a === '--wasm') opts.wasm = argv[++i]
    else if (a === '--generated') opts.generated = argv[++i]
    else if (a === '--split') opts.split = argv[++i]
    else if (a === '--pkg-dir') opts.pkgDir = argv[++i]
    else if (a === '--out') opts.out = argv[++i]
    else if (a === '--oracle-json') opts.oracleJson = argv[++i]
    else if (a === '--iters') opts.iters = Number(argv[++i])
    else if (a === '--warmup') opts.warmup = Number(argv[++i])
    else if (a === '--only') opts.only = argv[++i].split(',').filter(Boolean)
    else throw new Error(`unknown option: ${a}`)
  }
  if (opts.mode !== 'wasm' && opts.mode !== 'generated') {
    throw new Error('--mode must be "wasm" or "generated"')
  }
  if (!opts.wasm || !opts.pkgDir || !opts.out) {
    throw new Error('--wasm, --pkg-dir, and --out are required')
  }
  if (opts.mode === 'generated' && (!opts.generated || !opts.split)) {
    throw new Error('--generated and --split are required for --mode generated')
  }
  return opts
}

export const SYNTH_ROWS = 20000

export const LINEITEM_DDL = `CREATE TABLE lineitem AS
  SELECT
    CAST(DATE '1993-01-01' + CAST((i % 2200) AS INTEGER) AS DATE) AS l_shipdate,
    CASE WHEN i % 3 = 0 THEN 'A' WHEN i % 3 = 1 THEN 'N' ELSE 'R' END AS l_returnflag,
    CASE WHEN i % 2 = 0 THEN 'F' ELSE 'O' END AS l_linestatus,
    CAST((i % 50) + 1 AS DOUBLE) AS l_quantity,
    CAST((i % 1000) + 1 AS DOUBLE) AS l_extendedprice,
    CAST((i % 10) AS DOUBLE) / 100.0 AS l_discount,
    CAST((i % 5) AS DOUBLE) / 100.0 AS l_tax
  FROM range(${SYNTH_ROWS}) t(i)`

export const QUERIES = [
  {
    id: 'select_42',
    sql: 'SELECT 42::INTEGER AS answer',
    approx: false,
  },
  {
    id: 'sum_count_avg',
    sql: 'SELECT sum(v)::BIGINT AS s, count(*)::BIGINT AS c, avg(v)::DOUBLE AS a FROM (VALUES (1),(2),(3),(4)) t(v)',
    approx: true,
  },
  {
    id: 'group_by',
    sql: 'SELECT k, sum(v)::BIGINT AS n FROM (VALUES (1,8),(1,NULL),(1,34),(2,NULL)) t(k,v) GROUP BY k ORDER BY k',
    approx: false,
  },
  {
    id: 'order_by',
    sql: 'SELECT x FROM (VALUES (3),(1),(2),(5),(4)) t(x) ORDER BY x DESC',
    approx: false,
  },
  {
    id: 'hash_join',
    sql: `SELECT count(*)::BIGINT AS n, sum(a.v + b.v)::BIGINT AS s
          FROM (SELECT i AS v FROM range(0, 1000) t(i)) a
          JOIN (SELECT i AS v FROM range(0, 1000) t(i)) b ON a.v = b.v`,
    approx: false,
  },
  {
    id: 'bigint_arithmetic',
    sql: `SELECT 9007199254740993::BIGINT + 2::BIGINT AS add,
                 123456789::BIGINT * 987654321::BIGINT AS mul,
                 (9007199254740993::BIGINT - 9007199254740993::BIGINT) AS zero`,
    approx: false,
  },
  {
    id: 'decimal_precision',
    sql: `SELECT (CAST(12345.6789 AS DECIMAL(18,4)) + CAST(0.0011 AS DECIMAL(18,4))) AS dec_sum,
                 (CAST(999999999999.99 AS DECIMAL(18,2)) - CAST(0.01 AS DECIMAL(18,2))) AS dec_sub`,
    approx: false,
  },
  {
    id: 'string_filter',
    sql: `SELECT s FROM (VALUES ('alpha'),('beta'),('alphabet'),('gamma'),('alpaca')) t(s)
          WHERE s LIKE 'alp%' ORDER BY s`,
    approx: false,
  },
  {
    id: 'tpch_q1_synthetic',
    sql: `SELECT l_returnflag, l_linestatus,
                 sum(l_quantity)::DOUBLE AS sum_qty,
                 sum(l_extendedprice)::DOUBLE AS sum_base_price,
                 sum(l_extendedprice * (1 - l_discount))::DOUBLE AS sum_disc_price,
                 sum(l_extendedprice * (1 - l_discount) * (1 + l_tax))::DOUBLE AS sum_charge,
                 avg(l_quantity)::DOUBLE AS avg_qty,
                 avg(l_extendedprice)::DOUBLE AS avg_price,
                 avg(l_discount)::DOUBLE AS avg_disc,
                 count(*)::BIGINT AS count_order
          FROM lineitem
          WHERE l_shipdate <= DATE '1998-12-01' - INTERVAL '90' DAY
          GROUP BY l_returnflag, l_linestatus
          ORDER BY l_returnflag, l_linestatus`,
    approx: true,
  },
  {
    id: 'tpch_q6_synthetic',
    sql: `SELECT sum(l_extendedprice * l_discount)::DOUBLE AS revenue
          FROM lineitem
          WHERE l_shipdate >= DATE '1994-01-01'
            AND l_shipdate < DATE '1995-01-01'
            AND l_discount BETWEEN 0.05 AND 0.07
            AND l_quantity < 24`,
    approx: true,
  },
]

export function encodeValue(value) {
  if (value === null || value === undefined) return null
  if (typeof value === 'bigint') return { $bigint: value.toString() }
  if (ArrayBuffer.isView(value)) {
    return { $typed: value.constructor?.name ?? 'TypedArray', values: Array.from(value, (v) => (typeof v === 'bigint' ? v.toString() : v)) }
  }
  if (Array.isArray(value)) return value.map(encodeValue)
  if (value instanceof Date) return { $date: value.toISOString() }
  if (typeof value === 'object') {
    const out = {}
    for (const k of Object.keys(value)) out[k] = encodeValue(value[k])
    return out
  }
  return value
}

export function extractTable(arrowTable) {
  const fields = (arrowTable?.schema?.fields ?? []).map((f) => ({
    name: f.name,
    type: String(f.type),
    nullable: Boolean(f.nullable),
  }))
  const rows = arrowTable.toArray().map((row) => {
    const out = {}
    for (const key of Object.keys(row)) out[key] = encodeValue(row[key])
    return out
  })
  return { fields, row_count: rows.length, rows }
}

export function compareEncodedValues(actual, expected, { approx = false, relTol = 1e-9, absTol = 1e-9 } = {}) {
  if (actual === null || expected === null) return actual === expected
  if (typeof actual !== typeof expected) return false
  if (typeof actual === 'number') {
    if (Number.isNaN(actual) && Number.isNaN(expected)) return true
    if (approx) {
      return Math.abs(actual - expected) <= Math.max(absTol, relTol * Math.abs(expected))
    }
    return Object.is(actual, expected)
  }
  if (typeof actual !== 'object') return actual === expected
  if (Array.isArray(actual) !== Array.isArray(expected)) return false
  if (Array.isArray(actual)) {
    if (actual.length !== expected.length) return false
    for (let i = 0; i < actual.length; i++) {
      if (!compareEncodedValues(actual[i], expected[i], { approx, relTol, absTol })) return false
    }
    return true
  }
  // Exact match for $bigint, $typed (including Decimal128 Uint32Array), $date
  if ('$bigint' in expected || '$typed' in expected || '$date' in expected) {
    return JSON.stringify(actual) === JSON.stringify(expected)
  }
  const ak = Object.keys(actual)
  const ek = Object.keys(expected)
  if (ak.length !== ek.length) return false
  for (let i = 0; i < ek.length; i++) {
    if (ak[i] !== ek[i]) return false
    if (!compareEncodedValues(actual[ek[i]], expected[ek[i]], { approx, relTol, absTol })) return false
  }
  return true
}

export function verifyQueryAgainstOracle(actualTable, oracleTable, { approx = false } = {}) {
  const reasons = []
  if (JSON.stringify(actualTable.fields) !== JSON.stringify(oracleTable.fields)) {
    reasons.push(`schema_mismatch: actual=${JSON.stringify(actualTable.fields)} oracle=${JSON.stringify(oracleTable.fields)}`)
  }
  if (actualTable.row_count !== oracleTable.row_count) {
    reasons.push(`row_count_mismatch: actual=${actualTable.row_count} oracle=${oracleTable.row_count}`)
  }
  if (!compareEncodedValues(actualTable.rows, oracleTable.rows, { approx })) {
    reasons.push(`rows_mismatch`)
  }
  return { ok: reasons.length === 0, reasons }
}

async function main() {
  const opts = parseArgs(process.argv.slice(2))
  const oracleData = opts.oracleJson ? JSON.parse(readFileSync(resolve(opts.oracleJson), 'utf8')) : null
  const oracleById = new Map((oracleData?.queries ?? []).map((q) => [q.id, q]))

  const milestones = {
    D3: { reached: false, duration_ms: null, reason: 'not_executed' },
    D4: { reached: false, duration_ms: null, reason: 'not_executed' },
    D5: { reached: false, duration_ms: null, reason: 'not_executed' },
    D6: { reached: false, duration_ms: null, reason: 'not_executed' },
    D7: { reached: false, duration_ms: null, reason: 'not_executed' },
    D8: { reached: false, duration_ms: null, reason: 'not_executed' },
  }

  const wasmPath = resolve(opts.wasm)
  const require = createRequire(join(resolve(opts.pkgDir), 'package.json'))
  const tReq0 = performance.now()
  const duckdb = require('@duckdb/duckdb-wasm/dist/duckdb-node-blocking.cjs')
  const module_require_ms = performance.now() - tReq0

  // D3: load generated JS engine (or skip for native Wasm mode)
  const tD3 = performance.now()
  let engine = null
  if (opts.mode === 'generated') {
    const hostUrl = pathToFileURL(join(import.meta.dirname, '../duckdb_legacy_eh/emscripten-host.mjs')).href
    const { loadDuckDbEngine } = await import(hostUrl)
    engine = await loadDuckDbEngine(wasmPath, resolve(opts.generated), resolve(opts.split))
  }
  const engine_load_ms = performance.now() - tD3
  milestones.D3 = { reached: true, duration_ms: module_require_ms + engine_load_ms, reason: null }

  // D4: runtime initialized
  const tD4 = performance.now()
  const db = await duckdb.createDuckDB(
    { base: { mainModule: wasmPath, mainWorker: '' } },
    new duckdb.VoidLogger(),
    duckdb.NODE_RUNTIME,
  )
  let bindings = null
  if (opts.mode === 'generated') {
    db.instantiateWasm = function instantiateWasm(imports, receive) {
      if (bindings !== null) throw new Error('unexpected second engine instantiation')
      globalThis.DUCKDB_RUNTIME = Object.create(null)
      for (const key of Object.getOwnPropertyNames(this._runtime)) {
        if (key !== 'constructor') {
          globalThis.DUCKDB_RUNTIME[key] = Object.getOwnPropertyDescriptor(this._runtime, key).value
        }
      }
      bindings = engine.instantiate(imports)
      receive(bindings.instance, bindings.module)
      return []
    }
  }
  await db.instantiate()
  const runtime_init_ms = performance.now() - tD4
  const duckdbVersion = typeof db.getVersion === 'function' ? db.getVersion() : null
  milestones.D4 = { reached: true, duration_ms: runtime_init_ms, reason: null }

  // D5: database connection opened
  const tD5 = performance.now()
  const conn = db.connect()
  const connect_ms = performance.now() - tD5
  milestones.D5 = { reached: true, duration_ms: connect_ms, reason: null }

  const queriesOut = []
  const failures = []
  let ddl_load_ms = null
  let total_sql_ms = 0

  try {
    // D6: DDL and dataset load
    const tD6 = performance.now()
    conn.query(LINEITEM_DDL)
    ddl_load_ms = performance.now() - tD6
    milestones.D6 = { reached: true, duration_ms: ddl_load_ms, reason: null }

    // D7: SQL queries + verification
    const tD7 = performance.now()
    for (const q of QUERIES) {
      if (opts.only && !opts.only.includes(q.id)) continue
      const exec_ms = []
      const fetch_ms = []
      const total_ms = []
      let lastTable = null
      let status = 'pass'
      let verify = { ok: true, reasons: [] }
      let error = null
      try {
        for (let w = 0; w < opts.warmup; w++) {
          extractTable(conn.query(q.sql))
        }
        for (let i = 0; i < opts.iters; i++) {
          const t0 = performance.now()
          const res = conn.query(q.sql)
          const t1 = performance.now()
          lastTable = extractTable(res)
          const t2 = performance.now()
          exec_ms.push(t1 - t0)
          fetch_ms.push(t2 - t1)
          total_ms.push(t2 - t0)
          total_sql_ms += t2 - t0
        }
        if (oracleById.has(q.id)) {
          verify = verifyQueryAgainstOracle(lastTable, oracleById.get(q.id).table, { approx: q.approx })
          if (!verify.ok) {
            status = 'mismatch'
            failures.push({ id: q.id, reasons: verify.reasons })
          }
        }
      } catch (err) {
        status = 'error'
        error = String(err?.stack ?? err).slice(0, 2000)
        verify = { ok: false, reasons: [error] }
        failures.push({ id: q.id, reasons: [error] })
      }
      queriesOut.push({
        id: q.id,
        sql: q.sql,
        approx: q.approx,
        status,
        exec_ms,
        fetch_ms,
        total_ms,
        verify,
        error,
        table: lastTable,
      })
    }
    const d7_ms = performance.now() - tD7
    milestones.D7 = {
      reached: failures.length === 0,
      duration_ms: d7_ms,
      reason: failures.length === 0 ? null : `${failures.length} query verification failure(s)`,
    }
  } finally {
    // D8: teardown
    const tD8 = performance.now()
    try {
      conn.close()
    } catch {}
    const teardown_ms = performance.now() - tD8
    milestones.D8 = { reached: true, duration_ms: teardown_ms, reason: null }
  }

  const mem = process.memoryUsage()
  const resUsage = process.resourceUsage()
  const report = {
    schema: 'unwasm-phase25-duckdb-worker-v1',
    mode: opts.mode,
    timestamp_utc: new Date().toISOString(),
    node: process.version,
    v8: process.versions.v8,
    duckdb_version: duckdbVersion,
    milestones,
    timings: {
      module_require_ms,
      engine_load_ms,
      runtime_init_ms,
      connect_ms,
      init_total_ms: module_require_ms + engine_load_ms + runtime_init_ms + connect_ms,
      ddl_load_ms,
      total_sql_ms,
      teardown_ms: milestones.D8.duration_ms,
    },
    memory: {
      rss_bytes: mem.rss,
      heap_total_bytes: mem.heapTotal,
      heap_used_bytes: mem.heapUsed,
      external_bytes: mem.external,
      max_rss_kb: resUsage.maxRSS,
    },
    engine_calls: bindings?.calls ?? null,
    queries: queriesOut,
    failures,
    status: failures.length === 0 ? 'PASS' : 'FAIL',
  }

  writeFileSync(resolve(opts.out), JSON.stringify(report, null, 2))
  console.log(
    `[phase25-worker:${opts.mode}] ${report.status} init=${report.timings.init_total_ms.toFixed(1)}ms ddl=${(ddl_load_ms ?? 0).toFixed(1)}ms sql=${total_sql_ms.toFixed(1)}ms maxRSS=${(resUsage.maxRSS / 1024).toFixed(1)}MiB queries=${queriesOut.length} failures=${failures.length}`,
  )
  process.exit(failures.length === 0 ? 0 : 1)
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  main().catch((err) => {
    console.error(err)
    process.exit(1)
  })
}
