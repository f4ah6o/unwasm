// Runs the Phase 20 DuckDB SQL workload against the generated MoonBit engine
// through the unmodified upstream Emscripten host from tools/duckdb_legacy_eh.
//
// Usage:
//   node tools/phase20/duckdb_sql_workload.mjs \
//     <official-base.wasm> <generated-dir> <split-dir> <package-dir> <out.json> \
//     [--iters N] [--warmup N] [--only id,id]
//
// Every measured query is also checked against a JS-side oracle value; a
// mismatch is recorded in `failures` and makes the process exit non-zero.
import { createRequire } from 'node:module'
import { readFileSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { performance } from 'node:perf_hooks'
import { summarize } from './lib.mjs'

const argv = process.argv.slice(2)
const positional = []
const opts = { iters: 5, warmup: 1, only: null }
for (let i = 0; i < argv.length; i++) {
  const a = argv[i]
  if (a === '--iters') opts.iters = Number(argv[++i])
  else if (a === '--warmup') opts.warmup = Number(argv[++i])
  else if (a === '--only') opts.only = argv[++i].split(',').filter(Boolean)
  else positional.push(a)
}
const [wasmArg, generatedArg, chunksArg, packageDirArg, outArg] = positional
if (!wasmArg || !generatedArg || !chunksArg || !packageDirArg || !outArg) {
  throw new Error(
    'usage: duckdb_sql_workload.mjs <official-base.wasm> <generated> <split> <package-dir> <out.json> [--iters N] [--warmup N] [--only ids]',
  )
}

function encode(value) {
  if (typeof value === 'bigint') return { $bigint: value.toString() }
  if (Array.isArray(value)) return value.map(encode)
  if (value && typeof value === 'object') {
    if (value instanceof Date) return { $date: value.toISOString() }
    return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, encode(v)]))
  }
  return value
}

function deepEqual(a, b) {
  return JSON.stringify(encode(a)) === JSON.stringify(encode(b))
}

function rowsOf(result) {
  return result.toArray().map((row) => {
    const out = {}
    for (const key of Object.keys(row)) out[key] = row[key]
    return out
  })
}

function approxEqual(actual, expected, relTol = 1e-9, absTol = 1e-9) {
  if (typeof actual === 'number' && typeof expected === 'number') {
    return Math.abs(actual - expected) <= Math.max(absTol, relTol * Math.abs(expected))
  }
  if (Array.isArray(actual) && Array.isArray(expected)) {
    return actual.length === expected.length && actual.every((v, i) => approxEqual(v, expected[i], relTol, absTol))
  }
  if (actual && expected && typeof actual === 'object' && typeof expected === 'object') {
    const ak = Object.keys(actual)
    const ek = Object.keys(expected)
    return ak.length === ek.length && ak.every((k) => approxEqual(actual[k], expected[k], relTol, absTol))
  }
  return actual === expected
}

// ---- JS-side oracle for the synthetic TPC-H-shaped lineitem table ----------
const SYNTH_ROWS = 20000
function synthLineitem() {
  const rows = []
  for (let i = 0; i < SYNTH_ROWS; i++) {
    const day = i % 2200 // 1993-01-01 .. 1999-01-05
    const ship = new Date(Date.UTC(1993, 0, 1 + day))
    const flag = i % 3 === 0 ? 'A' : i % 3 === 1 ? 'N' : 'R'
    const status = i % 2 === 0 ? 'F' : 'O'
    const quantity = (i % 50) + 1
    const extendedprice = (i % 1000) + 1
    const discount = (i % 10) / 100
    const tax = (i % 5) / 100
    rows.push({ ship, flag, status, quantity, extendedprice, discount, tax })
  }
  return rows
}
const SYNTH_LINEITEM = synthLineitem()

function oracleQ1() {
  const cutoff = new Date(Date.UTC(1998, 11, 1) - 90 * 86400000)
  const groups = new Map()
  for (const r of SYNTH_LINEITEM) {
    if (!(r.ship <= cutoff)) continue
    const key = `${r.flag}|${r.status}`
    const g = groups.get(key) ?? { flag: r.flag, status: r.status, rows: [] }
    g.rows.push(r)
    groups.set(key, g)
  }
  return [...groups.values()]
    .sort((a, b) => (a.flag + a.status < b.flag + b.status ? -1 : 1))
    .map((g) => {
      const rs = g.rows
      const sum = (f) => rs.reduce((s, r) => s + f(r), 0)
      return {
        l_returnflag: g.flag,
        l_linestatus: g.status,
        sum_qty: sum((r) => r.quantity),
        sum_base_price: sum((r) => r.extendedprice),
        sum_disc_price: sum((r) => r.extendedprice * (1 - r.discount)),
        sum_charge: sum((r) => r.extendedprice * (1 - r.discount) * (1 + r.tax)),
        avg_qty: sum((r) => r.quantity) / rs.length,
        avg_price: sum((r) => r.extendedprice) / rs.length,
        avg_disc: sum((r) => r.discount) / rs.length,
        count_order: BigInt(rs.length),
      }
    })
}

function oracleQ6() {
  const lo = Date.UTC(1994, 0, 1)
  const hi = Date.UTC(1995, 0, 1)
  let revenue = 0
  for (const r of SYNTH_LINEITEM) {
    const t = r.ship.getTime()
    if (t >= lo && t < hi && r.discount >= 0.05 && r.discount <= 0.07 && r.quantity < 24) {
      revenue += r.extendedprice * r.discount
    }
  }
  return [{ revenue }]
}

// ---- SQL statements -------------------------------------------------------
const LINEITEM_DDL = `CREATE TABLE lineitem AS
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
  { id: 'select_42', sql: 'SELECT 42::INTEGER AS answer', expected: [{ answer: 42 }] },
  {
    id: 'sum_count_avg',
    sql: 'SELECT sum(v)::BIGINT AS s, count(*)::BIGINT AS c, avg(v)::DOUBLE AS a FROM (VALUES (1),(2),(3),(4)) t(v)',
    expected: [{ s: 10n, c: 4n, a: 2.5 }],
  },
  {
    id: 'group_by',
    sql: 'SELECT k, sum(v)::BIGINT AS n FROM (VALUES (1,8),(1,NULL),(1,34),(2,NULL)) t(k,v) GROUP BY k ORDER BY k',
    expected: [{ k: 1, n: 42n }, { k: 2, n: null }],
  },
  {
    id: 'order_by',
    sql: 'SELECT x FROM (VALUES (3),(1),(2),(5),(4)) t(x) ORDER BY x DESC',
    expected: [{ x: 5 }, { x: 4 }, { x: 3 }, { x: 2 }, { x: 1 }],
  },
  {
    id: 'hash_join',
    sql: `SELECT count(*)::BIGINT AS n, sum(a.v + b.v)::BIGINT AS s
          FROM (SELECT i AS v FROM range(0, 1000) t(i)) a
          JOIN (SELECT i AS v FROM range(0, 1000) t(i)) b ON a.v = b.v`,
    expected: [{ n: 1000n, s: 999000n }],
  },
  {
    id: 'integer_aggregate',
    sql: 'SELECT sum(i)::BIGINT AS s, min(i)::INTEGER AS mn, max(i)::INTEGER AS mx, count(*)::BIGINT AS c FROM range(0, 100000) t(i)',
    expected: [{ s: 4999950000n, mn: 0, mx: 99999, c: 100000n }],
  },
  {
    id: 'bigint_arithmetic',
    sql: `SELECT 9007199254740993::BIGINT + 2::BIGINT AS add,
                123456789::BIGINT * 987654321::BIGINT AS mul,
                (9007199254740993::BIGINT - 9007199254740993::BIGINT) AS zero`,
    expected: [
      {
        add: 9007199254740995n,
        mul: 123456789n * 987654321n,
        zero: 0n,
      },
    ],
  },
  {
    id: 'string_filter',
    sql: `SELECT s FROM (VALUES ('alpha'),('beta'),('alphabet'),('gamma'),('alpaca')) t(s)
          WHERE s LIKE 'alp%' ORDER BY s`,
    expected: [{ s: 'alpaca' }, { s: 'alpha' }, { s: 'alphabet' }],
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
    expected: oracleQ1,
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
    expected: oracleQ6,
    approx: true,
  },
]

const tModuleStart = performance.now()
const require = createRequire(join(resolve(packageDirArg), 'package.json'))
const tRequire0 = performance.now()
const duckdb = require('@duckdb/duckdb-wasm/dist/duckdb-node-blocking.cjs')
const require_ms = performance.now() - tRequire0

const wasmPath = resolve(wasmArg)
const tEngine0 = performance.now()
const { loadDuckDbEngine } = await import(pathToFileURL(join(import.meta.dirname, '../duckdb_legacy_eh/emscripten-host.mjs')).href)
const engine = await loadDuckDbEngine(wasmPath, resolve(generatedArg), resolve(chunksArg))
const engine_load_ms = performance.now() - tEngine0

const db = await duckdb.createDuckDB(
  { base: { mainModule: wasmPath, mainWorker: '' } },
  new duckdb.VoidLogger(),
  duckdb.NODE_RUNTIME,
)
let bindings
db.instantiateWasm = function instantiateWasm(imports, receive) {
  if (bindings !== undefined) throw new Error('unexpected second engine instantiation')
  globalThis.DUCKDB_RUNTIME = Object.create(null)
  for (const key of Object.getOwnPropertyNames(this._runtime)) {
    if (key !== 'constructor') globalThis.DUCKDB_RUNTIME[key] = Object.getOwnPropertyDescriptor(this._runtime, key).value
  }
  bindings = engine.instantiate(imports)
  receive(bindings.instance, bindings.module)
  return []
}

const failures = []
const tInit0 = performance.now()
await db.instantiate()
const runtime_init_ms = performance.now() - tInit0
const version = typeof db.getVersion === 'function' ? db.getVersion() : null
const tConnect0 = performance.now()
const c = db.connect()
const connect_ms = performance.now() - tConnect0

const queries = []
let setup = null
try {
  const tSetup0 = performance.now()
  c.query(LINEITEM_DDL)
  setup = { sql: 'CREATE TABLE lineitem (synthetic 20000 rows)', ms: performance.now() - tSetup0 }

  // Official TPC-H data generation is attempted, never assumed: the base
  // bundle may not ship or be able to INSTALL the tpch extension.
  try {
    c.query('INSTALL tpch')
    c.query('LOAD tpch')
    c.query('CALL dbgen(sf=0.01)')
    const n = rowsOf(c.query('SELECT count(*)::BIGINT AS n FROM lineitem'))[0]?.n
    setup.tpch_extension = { status: 'ok', lineitem_rows: encode(n) }
  } catch (err) {
    setup.tpch_extension = { status: 'unsupported', error: String(err?.message ?? err).slice(0, 500) }
  }

  for (const q of QUERIES) {
    if (opts.only && !opts.only.includes(q.id)) continue
    const rec = {
      id: q.id,
      sql: q.sql,
      status: 'fail',
      checks: [],
      warmup_ms: [],
      exec_samples_ms: [],
      fetch_samples_ms: [],
      samples_ms: [],
    }
    try {
      const expected = typeof q.expected === 'function' ? q.expected() : q.expected
      let lastRowCount = 0
      // Warm-up runs also act as the correctness oracle check.
      for (let i = 0; i < opts.warmup; i++) {
        const tw0 = performance.now()
        const rows = rowsOf(c.query(q.sql))
        rec.warmup_ms.push(performance.now() - tw0)
        lastRowCount = rows.length
        rec.checks.push(q.approx ? approxEqual(rows, expected) : deepEqual(rows, expected))
        if (rec.expected === undefined) rec.expected = encode(expected)
        rec.actual = encode(rows)
      }
      for (let i = 0; i < opts.iters; i++) {
        const t0 = performance.now()
        const stmtRes = c.query(q.sql)
        const tExec = performance.now()
        const rows = rowsOf(stmtRes)
        const tFetch = performance.now()
        rec.exec_samples_ms.push(tExec - t0)
        rec.fetch_samples_ms.push(tFetch - tExec)
        rec.samples_ms.push(tFetch - t0)
        lastRowCount = rows.length
        rec.checks.push(q.approx ? approxEqual(rows, expected) : deepEqual(rows, expected))
        if (rec.expected === undefined) rec.expected = encode(expected)
        rec.actual = encode(rows)
      }
      rec.rows = lastRowCount
      rec.insufficient_samples = opts.iters < 5
      rec.pass = rec.checks.length > 0 && rec.checks.every(Boolean)
      rec.status = rec.checks.length === 0 ? 'unverified' : rec.pass ? 'pass' : 'mismatch'
      rec.stats = summarize(rec.samples_ms)
      rec.exec_stats = summarize(rec.exec_samples_ms)
      rec.fetch_stats = summarize(rec.fetch_samples_ms)
      if (!rec.pass) failures.push({ id: q.id, reason: 'result mismatch', expected: rec.expected, actual: rec.actual })
    } catch (err) {
      rec.status = 'error'
      rec.error = String(err?.stack ?? err).slice(0, 2000)
      failures.push({ id: q.id, reason: rec.error })
    }
    queries.push(rec)
  }
  // Record the physical operator for the join / TPC-H-shaped queries so the
  // report does not claim "hash join" or "Q1/Q6" without checking the plan.
  const plans = {}
  for (const id of ['hash_join', 'tpch_q1_synthetic', 'tpch_q6_synthetic']) {
    const q = QUERIES.find((x) => x.id === id)
    if (!q) continue
    try {
      const rows = rowsOf(c.query(`EXPLAIN ${q.sql}`))
      const text = rows.map((r) => Object.values(r).join(' ')).join('\n')
      plans[id] = {
        uses_hash_join: /Hash Join|HASH_JOIN/i.test(text),
        uses_aggregate: /Aggregate|AGGREGATE/i.test(text),
        uses_order_by: /Order By|ORDER_BY/i.test(text),
        explain_tail: text.slice(0, 2500),
      }
    } catch (err) {
      plans[id] = { error: String(err?.message ?? err).slice(0, 300) }
    }
  }
  setup.plans = plans
} finally {
  const tClose0 = performance.now()
  try {
    c.close()
  } catch {}
  globalThis.__unwasmTeardownMs = performance.now() - tClose0
}

const resource = process.resourceUsage()
const result = {
  schema: 'unwasm-phase20-duckdb-sql-v1',
  timestamp_utc: new Date().toISOString(),
  node: process.version,
  v8: process.versions.v8,
  duckdb_version: version,
  wasm_sha256: (await import('./lib.mjs')).sha256File(wasmPath),
  package_dir: resolve(packageDirArg),
  timings: {
    module_require_ms: require_ms,
    engine_load_ms,
    runtime_init_ms,
    connect_ms,
    setup,
    teardown_ms: globalThis.__unwasmTeardownMs ?? null,
    script_until_ready_ms: performance.now() - tModuleStart,
  },
  engine_calls: bindings?.calls ?? null,
  last_exported_function_index: bindings?.lastExport ?? null,
  process_max_rss_kb: resource.maxRSS,
  queries,
  failures,
  status: failures.length === 0 ? 'PASS' : 'FAIL',
}
writeFileSync(resolve(outArg), JSON.stringify(result, null, 2))
console.log(
  `[duckdb-sql] ${result.status} version=${version} require=${require_ms.toFixed(1)}ms engine_load=${engine_load_ms.toFixed(1)}ms init=${runtime_init_ms.toFixed(1)}ms queries=${queries.length} failures=${failures.length}`,
)
process.exit(failures.length === 0 ? 0 : 1)
