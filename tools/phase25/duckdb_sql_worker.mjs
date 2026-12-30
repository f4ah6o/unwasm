#!/usr/bin/env node
/**
 * Phase 25/26 DuckDB-Wasm End-to-End SQL Worker.
 *
 * Executes milestones D3-D8 in either:
 *   --mode wasm       (Original DuckDB-Wasm oracle; checks internal self-consistency when --iters > 1)
 *   --mode generated  (unwasm transpiled MoonBit JS via emscripten-host.mjs; --oracle-json MANDATORY)
 *
 * Records separated startup/init timings, DDL load timing, per-query SQL
 * execution & fetch timings, verification cost (`verify_ms`), Arrow schema/types,
 * row counts, memory usage (RSS + JS heap), and verifies every query and every
 * iteration against the oracle payload.
 *
 * Node 18+ compatible (avoids import.meta.dirname).
 */
import { createRequire } from 'node:module'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { performance } from 'node:perf_hooks'

const __dirname = dirname(fileURLToPath(import.meta.url))

export const DEFAULT_FLOAT_TOLERANCE = Object.freeze({
  relTol: 1e-9,
  absTol: 1e-9,
})

/**
 * Verify monotonic wall-clock timing accounting against summed stage components.
 * Explicitly flags double-counting (sum > wall + tolerance) and unattributed
 * gaps (wall - sum > tolerance).
 */
export function computeTimingAccounting({ wallMs, components = {}, toleranceMs = 5.0 } = {}) {
  const cleanComponents = {}
  let sumMs = 0
  let invalidComponent = false
  for (const [k, v] of Object.entries(components || {})) {
    if (typeof v === 'number' && Number.isFinite(v) && v >= 0) {
      cleanComponents[k] = v
      sumMs += v
    } else if (v !== null && v !== undefined) {
      invalidComponent = true
    }
  }
  const wallValid = typeof wallMs === 'number' && Number.isFinite(wallMs) && wallMs >= 0
  const unattributedMs = wallValid ? wallMs - sumMs : null
  const doubleCountedMs = wallValid && sumMs > wallMs ? sumMs - wallMs : 0
  const doubleCountingDetected = wallValid ? sumMs - wallMs > toleranceMs : false
  const unattributedExceeded = wallValid ? wallMs - sumMs > toleranceMs : false
  return {
    ok: wallValid && !invalidComponent && !doubleCountingDetected && !unattributedExceeded,
    wall_ms: wallValid ? wallMs : null,
    sum_ms: sumMs,
    unattributed_ms: unattributedMs,
    double_counted_ms: doubleCountedMs,
    tolerance_ms: toleranceMs,
    double_counting_detected: doubleCountingDetected,
    unattributed_exceeded: unattributedExceeded,
    components: cleanComponents,
  }
}

/**
 * Evaluate measurement integrity separately from SQL correctness.
 * Fails closed when timing accounting fails (double-counting or unattributed gap)
 * or when required timing fields are missing/non-finite/negative.
 */
export function evaluateMeasurementValidity(timings, { requiredKeys = [] } = {}) {
  const reasons = []
  if (!timings || typeof timings !== 'object') {
    return { ok: false, reasons: ['timings_missing'] }
  }
  const acct = timings.init_accounting
  if (!acct || typeof acct !== 'object') {
    reasons.push('init_accounting_missing')
  } else if (acct.ok !== true) {
    if (acct.double_counting_detected) {
      reasons.push(`init_accounting_double_counting:${Number(acct.double_counted_ms ?? 0).toFixed(3)}ms`)
    }
    if (acct.unattributed_exceeded) {
      reasons.push(`init_accounting_unattributed_gap:${Number(acct.unattributed_ms ?? 0).toFixed(3)}ms`)
    }
    if (!acct.double_counting_detected && !acct.unattributed_exceeded) {
      reasons.push('init_accounting_invalid')
    }
  }
  for (const key of requiredKeys) {
    const val = timings[key]
    if (typeof val !== 'number' || !Number.isFinite(val) || val < 0) {
      reasons.push(`missing_or_invalid_timing:${key}`)
    }
  }
  return { ok: reasons.length === 0, reasons }
}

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
    relTol: DEFAULT_FLOAT_TOLERANCE.relTol,
    absTol: DEFAULT_FLOAT_TOLERANCE.absTol,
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
    else if (a === '--rel-tol') opts.relTol = Number(argv[++i])
    else if (a === '--abs-tol') opts.absTol = Number(argv[++i])
    else throw new Error(`unknown option: ${a}`)
  }
  if (opts.mode !== 'wasm' && opts.mode !== 'generated') {
    throw new Error('--mode must be "wasm" or "generated"')
  }
  if (!opts.wasm || !opts.pkgDir || !opts.out) {
    throw new Error('--wasm, --pkg-dir, and --out are required')
  }
  if (!Number.isInteger(opts.iters) || opts.iters < 1) {
    throw new Error('--iters must be a positive integer')
  }
  if (!Number.isInteger(opts.warmup) || opts.warmup < 0) {
    throw new Error('--warmup must be a non-negative integer')
  }
  if (!Number.isFinite(opts.relTol) || opts.relTol < 0 || !Number.isFinite(opts.absTol) || opts.absTol < 0) {
    throw new Error('--rel-tol and --abs-tol must be finite non-negative numbers')
  }
  if (opts.mode === 'generated') {
    if (!opts.generated || !opts.split) {
      throw new Error('--generated and --split are required for --mode generated')
    }
    if (!opts.oracleJson) {
      throw new Error('--oracle-json is MANDATORY for --mode generated')
    }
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

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
}

function isValidTableShape(table) {
  return (
    isPlainObject(table) &&
    Array.isArray(table.fields) &&
    Number.isInteger(table.row_count) &&
    table.row_count >= 0 &&
    Array.isArray(table.rows)
  )
}


export function validateRunConfig({ iters = 1, runs = 1, warmup = 0, relTol = 1e-6, absTol = 1e-9 } = {}) {
  const errors = []
  if (!Number.isInteger(iters) || iters <= 0) {
    errors.push(`invalid iters: ${iters} (must be positive integer >= 1)`)
  }
  if (!Number.isInteger(runs) || runs <= 0) {
    errors.push(`invalid runs: ${runs} (must be positive integer >= 1)`)
  }
  if (!Number.isInteger(warmup) || warmup < 0) {
    errors.push(`invalid warmup: ${warmup} (must be non-negative integer)`)
  }
  if (typeof relTol !== 'number' || !Number.isFinite(relTol) || relTol < 0) {
    errors.push(`invalid relTol: ${relTol}`)
  }
  if (typeof absTol !== 'number' || !Number.isFinite(absTol) || absTol < 0) {
    errors.push(`invalid absTol: ${absTol}`)
  }
  return { ok: errors.length === 0, errors }
}

export function verifyCrossRunConsistency(runs, oracleData, tolerance = DEFAULT_FLOAT_TOLERANCE) {
  const failures = []
  if (!Array.isArray(runs) || runs.length === 0) {
    return { ok: false, comparedQueryCount: 0, passedComparisonCount: 0, failedComparisonCount: 0, failures: ['no_runs_recorded'] }
  }
  const ov = validateOraclePayload(oracleData)
  if (!ov.ok) {
    return { ok: false, comparedQueryCount: 0, passedComparisonCount: 0, failedComparisonCount: 0, failures: ov.reasons }
  }
  let comparedQueryCount = 0
  let passedComparisonCount = 0
  let failedComparisonCount = 0
  for (let i = 0; i < runs.length; i++) {
    const run = runs[i]
    const res = verifyRunAgainstOracle(run?.queries ?? [], oracleData, tolerance)
    comparedQueryCount += res.comparedQueryCount
    passedComparisonCount += res.passedComparisonCount
    failedComparisonCount += res.failedComparisonCount
    if (!res.ok) {
      failures.push(...res.failures.map((f) => `run[${i}]: ${f}`))
    }
  }
  if (comparedQueryCount === 0) {
    failures.push('zero_cross_run_comparisons')
  }
  return {
    ok: failures.length === 0 && comparedQueryCount > 0 && passedComparisonCount === comparedQueryCount,
    runsChecked: runs.length,
    comparedQueryCount,
    passedComparisonCount,
    failedComparisonCount,
    failures,
  }
}

export function encodeValue(value) {
  if (value === null || value === undefined) return null
  if (typeof value === 'bigint') return { $bigint: value.toString() }
  if (ArrayBuffer.isView(value)) {
    return {
      $typed: value.constructor?.name ?? 'TypedArray',
      values: Array.from(value, (v) => (typeof v === 'bigint' ? v.toString() : v)),
    }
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

export function compareEncodedValues(
  actual,
  expected,
  { approx = false, relTol = DEFAULT_FLOAT_TOLERANCE.relTol, absTol = DEFAULT_FLOAT_TOLERANCE.absTol } = {},
) {
  // Strict NULL equality: null !== 0, null !== undefined, null !== false, null !== ''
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
  // Exact string/component match for $bigint (no Number truncation), $typed (Decimal128 Uint32Array), $date, $decimal
  const isSpecial = (o) => '$bigint' in o || '$typed' in o || '$date' in o || '$decimal' in o
  if (isSpecial(expected) || isSpecial(actual)) {
    if (!isSpecial(expected) || !isSpecial(actual)) return false
    if ('$bigint' in expected || '$bigint' in actual) {
      return (
        typeof actual.$bigint === 'string' &&
        typeof expected.$bigint === 'string' &&
        actual.$bigint === expected.$bigint &&
        Object.keys(actual).length === 1 &&
        Object.keys(expected).length === 1
      )
    }
    if ('$decimal' in expected || '$decimal' in actual) {
      return (
        typeof actual.$decimal === 'string' &&
        typeof expected.$decimal === 'string' &&
        actual.$decimal === expected.$decimal &&
        Object.keys(actual).length === 1 &&
        Object.keys(expected).length === 1
      )
    }
    if ('$date' in expected || '$date' in actual) {
      return (
        typeof actual.$date === 'string' &&
        typeof expected.$date === 'string' &&
        actual.$date === expected.$date &&
        Object.keys(actual).length === 1 &&
        Object.keys(expected).length === 1
      )
    }
    if ('$typed' in expected || '$typed' in actual) {
      return (
        actual.$typed === expected.$typed &&
        Array.isArray(actual.values) &&
        Array.isArray(expected.values) &&
        actual.values.length === expected.values.length &&
        actual.values.every((v, i) => v === expected.values[i])
      )
    }
    return false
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

/**
 * Validate a loaded oracle JSON payload before any verification is attempted.
 * Rejects missing/non-object payloads, failed oracle runs, empty query lists,
 * duplicate query IDs, missing/invalid table shapes, and missing expected query IDs.
 */
export function validateOraclePayload(oracleData, { expectedQueryIds = null } = {}) {
  const reasons = []
  if (!isPlainObject(oracleData)) {
    return { ok: false, reasons: ['oracle_payload_not_an_object'], oracleById: new Map() }
  }
  if (oracleData.status !== undefined && oracleData.status !== 'PASS') {
    reasons.push(`oracle_generation_failed: status=${oracleData.status}`)
  }
  if (Array.isArray(oracleData.failures) && oracleData.failures.length > 0) {
    reasons.push(`oracle_has_failures: count=${oracleData.failures.length}`)
  }
  if (!Array.isArray(oracleData.queries)) {
    return { ok: false, reasons: [...reasons, 'oracle_queries_not_an_array'], oracleById: new Map() }
  }
  if (oracleData.queries.length === 0) {
    return { ok: false, reasons: [...reasons, 'oracle_queries_empty'], oracleById: new Map() }
  }

  const oracleById = new Map()
  const duplicateIds = new Set()
  for (const q of oracleData.queries) {
    if (!isPlainObject(q) || typeof q.id !== 'string' || q.id.length === 0) {
      reasons.push('oracle_query_missing_id')
      continue
    }
    if (oracleById.has(q.id)) {
      duplicateIds.add(q.id)
      continue
    }
    if (q.status !== undefined && q.status !== 'pass') {
      reasons.push(`oracle_query_failed: ${q.id} status=${q.status}`)
    }
    if (!isValidTableShape(q.table)) {
      reasons.push(`oracle_query_invalid_table: ${q.id}`)
      continue
    }
    if (q.table.rows.length !== q.table.row_count) {
      reasons.push(`oracle_query_row_count_inconsistent: ${q.id} row_count=${q.table.row_count} rows_length=${q.table.rows.length}`)
    }
    oracleById.set(q.id, q)
  }

  for (const dup of duplicateIds) {
    reasons.push(`oracle_duplicate_query_id: ${dup}`)
  }

  if (Array.isArray(expectedQueryIds)) {
    if (expectedQueryIds.length === 0) {
      reasons.push('expected_query_ids_empty')
    }
    const seenExpected = new Set()
    for (const id of expectedQueryIds) {
      if (seenExpected.has(id)) {
        reasons.push(`expected_duplicate_query_id: ${id}`)
        continue
      }
      seenExpected.add(id)
      if (!oracleById.has(id)) {
        reasons.push(`oracle_missing_expected_query: ${id}`)
      }
    }
  }

  return {
    ok: reasons.length === 0,
    reasons,
    oracleById,
  }
}

export function verifyQueryAgainstOracle(
  actualTable,
  oracleTable,
  {
    approx = false,
    relTol = DEFAULT_FLOAT_TOLERANCE.relTol,
    absTol = DEFAULT_FLOAT_TOLERANCE.absTol,
  } = {},
) {
  const reasons = []
  if (!isValidTableShape(actualTable)) {
    return {
      ok: false,
      status: 'FAIL',
      reasons: ['actual_table_invalid'],
      tolerance: { approx, relTol, absTol },
    }
  }
  if (!isValidTableShape(oracleTable)) {
    return {
      ok: false,
      status: 'FAIL',
      reasons: ['oracle_table_invalid'],
      tolerance: { approx, relTol, absTol },
    }
  }
  if (actualTable.fields.length !== oracleTable.fields.length) {
    reasons.push(`schema_field_count_mismatch: actual=${actualTable.fields.length} oracle=${oracleTable.fields.length}`)
  } else {
    for (let i = 0; i < oracleTable.fields.length; i++) {
      const af = actualTable.fields[i]
      const ef = oracleTable.fields[i]
      if (af?.name !== ef?.name) {
        reasons.push(`column_name_mismatch[${i}]: actual=${af?.name} oracle=${ef?.name}`)
      }
      if (af?.type !== ef?.type) {
        reasons.push(`column_type_mismatch[${i}]: actual=${af?.type} oracle=${ef?.type}`)
      }
      if (Boolean(af?.nullable) !== Boolean(ef?.nullable)) {
        reasons.push(`column_nullable_mismatch[${i}]: actual=${af?.nullable} oracle=${ef?.nullable}`)
      }
    }
  }
  if (actualTable.row_count !== oracleTable.row_count || actualTable.rows.length !== oracleTable.rows.length) {
    reasons.push(
      `row_count_mismatch: actual_row_count=${actualTable.row_count} actual_rows=${actualTable.rows.length} oracle_row_count=${oracleTable.row_count} oracle_rows=${oracleTable.rows.length}`,
    )
  } else if (!compareEncodedValues(actualTable.rows, oracleTable.rows, { approx, relTol, absTol })) {
    // Identify first differing row for clear diagnostics.
    let diffRow = -1
    for (let r = 0; r < oracleTable.rows.length; r++) {
      if (!compareEncodedValues(actualTable.rows[r], oracleTable.rows[r], { approx, relTol, absTol })) {
        diffRow = r
        break
      }
    }
    reasons.push(diffRow >= 0 ? `rows_mismatch_at_row_${diffRow}` : 'rows_mismatch')
  }
  return {
    ok: reasons.length === 0,
    status: reasons.length === 0 ? 'PASS' : 'FAIL',
    reasons,
    tolerance: { approx, relTol, absTol },
  }
}

/**
 * Verify EVERY iteration of a single query against the oracle table (never just the last).
 */
export function verifyAllIterationsAgainstOracle(
  iterationTables,
  oracleTable,
  {
    approx = false,
    relTol = DEFAULT_FLOAT_TOLERANCE.relTol,
    absTol = DEFAULT_FLOAT_TOLERANCE.absTol,
  } = {},
) {
  if (!Array.isArray(iterationTables) || iterationTables.length === 0) {
    return {
      ok: false,
      status: 'FAIL',
      reasons: ['no_iterations_recorded'],
      iterations_checked: 0,
      tolerance: { approx, relTol, absTol },
    }
  }
  const reasons = []
  for (let i = 0; i < iterationTables.length; i++) {
    const res = verifyQueryAgainstOracle(iterationTables[i], oracleTable, { approx, relTol, absTol })
    if (!res.ok) {
      for (const r of res.reasons) {
        reasons.push(`iter_${i}:${r}`)
      }
    }
  }
  return {
    ok: reasons.length === 0,
    status: reasons.length === 0 ? 'PASS' : 'FAIL',
    reasons,
    iterations_checked: iterationTables.length,
    tolerance: { approx, relTol, absTol },
  }
}

/**
 * In oracle mode (--mode wasm) with multiple iterations, verify every iteration
 * matches iteration 0 (internal self-consistency).
 */
export function verifyOracleSelfConsistency(
  iterationTables,
  {
    approx = false,
    relTol = DEFAULT_FLOAT_TOLERANCE.relTol,
    absTol = DEFAULT_FLOAT_TOLERANCE.absTol,
  } = {},
) {
  if (!Array.isArray(iterationTables) || iterationTables.length === 0) {
    return {
      ok: false,
      status: 'FAIL',
      reasons: ['no_iterations_recorded'],
      iterations_checked: 0,
      tolerance: { approx, relTol, absTol },
    }
  }
  const baseline = iterationTables[0]
  if (!isValidTableShape(baseline)) {
    return {
      ok: false,
      status: 'FAIL',
      reasons: ['iter_0:invalid_oracle_table'],
      iterations_checked: iterationTables.length,
      tolerance: { approx, relTol, absTol },
    }
  }
  const reasons = []
  for (let i = 1; i < iterationTables.length; i++) {
    const res = verifyQueryAgainstOracle(iterationTables[i], baseline, { approx, relTol, absTol })
    if (!res.ok) {
      for (const r of res.reasons) {
        reasons.push(`self_consistency_iter_${i}:${r}`)
      }
    }
  }
  return {
    ok: reasons.length === 0,
    status: reasons.length === 0 ? 'PASS' : 'FAIL',
    reasons,
    iterations_checked: iterationTables.length,
    tolerance: { approx, relTol, absTol },
  }
}

/**
 * End-to-end pure verification of a complete run's queries against an oracle payload.
 * Enforces:
 *   - valid, non-empty oracle with no duplicates and no failed status
 *   - no duplicate query IDs in actual results
 *   - no missing expected query IDs
 *   - no unexpected extra query IDs
 *   - every iteration of every query matches oracle
 *   - fails if 0 queries verified
 */
export function verifyRunAgainstOracle(
  actualQueries,
  oracleData,
  {
    expectedQueryIds = null,
    relTol = DEFAULT_FLOAT_TOLERANCE.relTol,
    absTol = DEFAULT_FLOAT_TOLERANCE.absTol,
  } = {},
) {
  const oracleCheck = validateOraclePayload(oracleData, { expectedQueryIds })
  const reasons = [...oracleCheck.reasons]
  const perQuery = {}
  if (!oracleCheck.ok) {
    return {
      ok: false,
      status: 'FAIL',
      verified_queries: 0,
      reasons,
      per_query: perQuery,
      tolerance: { relTol, absTol },
    }
  }
  if (!Array.isArray(actualQueries) || actualQueries.length === 0) {
    return {
      ok: false,
      status: 'FAIL',
      verified_queries: 0,
      reasons: ['actual_queries_empty'],
      per_query: perQuery,
      tolerance: { relTol, absTol },
    }
  }

  const expectedSet = new Set(expectedQueryIds ?? [...oracleCheck.oracleById.keys()])
  const seenActual = new Set()
  let verifiedCount = 0

  for (const aq of actualQueries) {
    if (!isPlainObject(aq) || typeof aq.id !== 'string' || aq.id.length === 0) {
      reasons.push('actual_query_missing_id')
      continue
    }
    if (seenActual.has(aq.id)) {
      reasons.push(`actual_duplicate_query_id: ${aq.id}`)
      continue
    }
    seenActual.add(aq.id)
    if (!expectedSet.has(aq.id)) {
      reasons.push(`unexpected_extra_query_id: ${aq.id}`)
      continue
    }
    const oq = oracleCheck.oracleById.get(aq.id)
    if (!oq) {
      reasons.push(`oracle_missing_query: ${aq.id}`)
      continue
    }
    const tables = Array.isArray(aq.tables)
      ? aq.tables
      : aq.table !== undefined
        ? [aq.table]
        : []
    const approx = Boolean(aq.approx ?? oq.approx ?? false)
    const v = verifyAllIterationsAgainstOracle(tables, oq.table, { approx, relTol, absTol })
    perQuery[aq.id] = v
    if (!v.ok) {
      for (const r of v.reasons) reasons.push(`${aq.id}:${r}`)
    } else {
      verifiedCount += 1
    }
  }

  for (const id of expectedSet) {
    if (!seenActual.has(id)) {
      reasons.push(`actual_missing_expected_query: ${id}`)
    }
  }

  if (verifiedCount === 0) {
    reasons.push('zero_queries_verified')
  }

  return {
    ok: reasons.length === 0,
    status: reasons.length === 0 ? 'PASS' : 'FAIL',
    verified_queries: verifiedCount,
    comparedQueryCount: actualQueries.length,
    passedComparisonCount: verifiedCount,
    failedComparisonCount: Math.max(0, actualQueries.length - verifiedCount),
    reasons,
    per_query: perQuery,
    tolerance: { relTol, absTol },
  }
}

function loadMandatoryOracle(oracleJsonPath, expectedQueryIds) {
  const absPath = resolve(oracleJsonPath)
  if (!existsSync(absPath)) {
    throw new Error(`oracle JSON not found: ${absPath}`)
  }
  let parsed
  try {
    parsed = JSON.parse(readFileSync(absPath, 'utf8'))
  } catch (err) {
    throw new Error(`failed to parse oracle JSON (${absPath}): ${err.message}`)
  }
  const check = validateOraclePayload(parsed, { expectedQueryIds })
  if (!check.ok) {
    throw new Error(`invalid oracle JSON (${absPath}): ${check.reasons.join('; ')}`)
  }
  return check.oracleById
}

async function main() {
  const opts = parseArgs(process.argv.slice(2))
  const selectedQueries = opts.only
    ? QUERIES.filter((q) => opts.only.includes(q.id))
    : QUERIES
  const selectedIds = selectedQueries.map((q) => q.id)
  if (selectedQueries.length === 0) {
    throw new Error('no queries selected to run')
  }

  // In --mode generated, --oracle-json is mandatory and validated fail-fast BEFORE running.
  let oracleById = null
  if (opts.mode === 'generated') {
    oracleById = loadMandatoryOracle(opts.oracleJson, selectedIds)
  } else if (opts.oracleJson) {
    oracleById = loadMandatoryOracle(opts.oracleJson, selectedIds)
  }

  const tolerance = { relTol: opts.relTol, absTol: opts.absTol }

  const milestones = {
    D3: { reached: false, status: 'NOT_RUN', duration_ms: null, reason: 'not_executed' },
    D4: { reached: false, status: 'NOT_RUN', duration_ms: null, reason: 'not_executed' },
    D5: { reached: false, status: 'NOT_RUN', duration_ms: null, reason: 'not_executed' },
    D6: { reached: false, status: 'NOT_RUN', duration_ms: null, reason: 'not_executed' },
    D7: { reached: false, status: 'NOT_RUN', duration_ms: null, reason: 'not_executed' },
    D8: { reached: false, status: 'NOT_RUN', duration_ms: null, reason: 'not_executed' },
  }

  const wasmPath = resolve(opts.wasm)
  const require = createRequire(join(resolve(opts.pkgDir), 'package.json'))
  const tWorkerStart = performance.now()
  const tReq0 = performance.now()
  const duckdb = require('@duckdb/duckdb-wasm/dist/duckdb-node-blocking.cjs')
  const module_require_ms = performance.now() - tReq0

  // D3: load generated JS engine (or skip for native Wasm mode)
  const tD3 = performance.now()
  let engine = null
  if (opts.mode === 'generated') {
    const hostUrl = pathToFileURL(join(__dirname, '../duckdb_legacy_eh/emscripten-host.mjs')).href
    const { loadDuckDbEngine } = await import(hostUrl)
    engine = await loadDuckDbEngine(wasmPath, resolve(opts.generated), resolve(opts.split))
  }
  const engine_load_ms = performance.now() - tD3
  milestones.D3 = { reached: true, status: 'PASS', duration_ms: module_require_ms + engine_load_ms, reason: null }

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
  const tVer0 = performance.now()
  const duckdbVersion = typeof db.getVersion === 'function' ? db.getVersion() : null
  const get_version_ms = performance.now() - tVer0
  milestones.D4 = { reached: true, status: 'PASS', duration_ms: runtime_init_ms, reason: null }

  // D5: database connection opened
  const tD5 = performance.now()
  const conn = db.connect()
  const connect_ms = performance.now() - tD5
  const wall_start_to_connect_ms = performance.now() - tWorkerStart
  milestones.D5 = { reached: true, status: 'PASS', duration_ms: connect_ms, reason: null }

  const queriesOut = []
  const failures = []
  let ddl_load_ms = null
  let total_warmup_ms = 0
  let total_sql_ms = 0
  let total_verify_ms = 0
  let wall_start_to_first_sql_ms = null
  let verifiedQueries = 0

  try {
    // D6: DDL and dataset load
    const tD6 = performance.now()
    conn.query(LINEITEM_DDL)
    ddl_load_ms = performance.now() - tD6
    milestones.D6 = { reached: true, status: 'PASS', duration_ms: ddl_load_ms, reason: null }

    // D7: SQL queries + verification (separated warmup_ms and verify_ms)
    const tD7 = performance.now()
    for (const q of selectedQueries) {
      const exec_ms = []
      const fetch_ms = []
      const total_ms = []
      const iterTables = []
      let status = 'unverified'
      let verify = { ok: false, status: 'UNVERIFIED', reasons: ['not_verified'] }
      let warmup_ms = 0
      let verify_ms = 0
      let error = null
      try {
        if (opts.warmup > 0) {
          const tW0 = performance.now()
          for (let w = 0; w < opts.warmup; w++) {
            extractTable(conn.query(q.sql))
          }
          warmup_ms = performance.now() - tW0
          total_warmup_ms += warmup_ms
        }
        for (let i = 0; i < opts.iters; i++) {
          const t0 = performance.now()
          const res = conn.query(q.sql)
          const t1 = performance.now()
          const tbl = extractTable(res)
          const t2 = performance.now()
          if (wall_start_to_first_sql_ms === null) {
            wall_start_to_first_sql_ms = t2 - tWorkerStart
          }
          iterTables.push(tbl)
          exec_ms.push(t1 - t0)
          fetch_ms.push(t2 - t1)
          total_ms.push(t2 - t0)
          total_sql_ms += t2 - t0
        }

        const tV0 = performance.now()
        if (oracleById !== null) {
          if (!oracleById.has(q.id)) {
            verify = { ok: false, status: 'FAIL', reasons: [`oracle_missing_query:${q.id}`] }
          } else {
            verify = verifyAllIterationsAgainstOracle(iterTables, oracleById.get(q.id).table, {
              approx: q.approx,
              ...tolerance,
            })
          }
          if (verify.ok) {
            status = 'pass'
            verifiedQueries += 1
          } else {
            status = 'mismatch'
            failures.push({ id: q.id, reasons: verify.reasons })
          }
        } else if (opts.mode === 'wasm') {
          if (opts.iters > 1) {
            verify = verifyOracleSelfConsistency(iterTables, { approx: q.approx, ...tolerance })
            if (verify.ok) {
              status = 'pass'
              verifiedQueries += 1
            } else {
              status = 'mismatch'
              failures.push({ id: q.id, reasons: verify.reasons })
            }
          } else {
            verify = {
              ok: true,
              status: 'ORACLE_BASELINE',
              reasons: [],
              iterations_checked: iterTables.length,
              tolerance: { approx: q.approx, ...tolerance },
            }
            status = 'pass'
            verifiedQueries += 1
          }
        }
        verify_ms = performance.now() - tV0
        total_verify_ms += verify_ms
      } catch (err) {
        status = 'error'
        error = String(err?.stack ?? err).slice(0, 2000)
        verify = { ok: false, status: 'FAIL', reasons: [error] }
        failures.push({ id: q.id, reasons: [error] })
      }
      const lastTable = iterTables.length > 0 ? iterTables[iterTables.length - 1] : null
      queriesOut.push({
        id: q.id,
        sql: q.sql,
        approx: q.approx,
        status,
        exec_ms,
        fetch_ms,
        total_ms,
        warmup_ms,
        verify_ms,
        verify,
        error,
        table: lastTable,
      })
    }

    if (verifiedQueries === 0) {
      failures.push({ id: '__oracle__', reasons: ['zero_queries_verified'] })
    }

    const d7_ms = performance.now() - tD7
    const d7Ok = failures.length === 0 && verifiedQueries > 0
    milestones.D7 = {
      reached: d7Ok,
      status: d7Ok ? 'PASS' : 'FAIL',
      duration_ms: d7_ms,
      reason: d7Ok ? null : `${failures.length} query verification failure(s)`,
    }
  } finally {
    // D8: teardown
    const tD8 = performance.now()
    try {
      conn.close()
    } catch {}
    const teardown_ms = performance.now() - tD8
    milestones.D8 = { reached: true, status: 'PASS', duration_ms: teardown_ms, reason: null }
  }

  const mem = process.memoryUsage()
  const resUsage = process.resourceUsage()
  const timingsPayload = {
    module_require_ms,
    engine_load_ms,
    runtime_init_ms,
    get_version_ms,
    connect_ms,
    init_total_ms: module_require_ms + engine_load_ms + runtime_init_ms + connect_ms,
    init_with_version_ms: module_require_ms + engine_load_ms + runtime_init_ms + get_version_ms + connect_ms,
    wall_start_to_connect_ms,
    wall_start_to_first_sql_ms,
    ddl_load_ms,
    total_warmup_ms,
    total_sql_ms,
    total_verify_ms,
    teardown_ms: milestones.D8.duration_ms,
    init_accounting: computeTimingAccounting({
      wallMs: wall_start_to_connect_ms,
      components: {
        module_require_ms,
        engine_load_ms,
        runtime_init_ms,
        get_version_ms,
        connect_ms,
      },
    }),
  }
  const sqlCorrectnessPassed = failures.length === 0 && verifiedQueries > 0
  const measurementCheck = evaluateMeasurementValidity(timingsPayload, {
    requiredKeys: [
      'module_require_ms',
      'engine_load_ms',
      'runtime_init_ms',
      'get_version_ms',
      'connect_ms',
      'wall_start_to_connect_ms',
      'ddl_load_ms',
      'total_sql_ms',
    ],
  })
  const report = {
    schema: 'unwasm-phase26-duckdb-worker-v1',
    mode: opts.mode,
    cold_or_warm: opts.warmup > 0 ? 'warm' : 'cold',
    warmup_iterations: opts.warmup,
    timestamp_utc: new Date().toISOString(),
    node: process.version,
    v8: process.versions.v8,
    duckdb_version: duckdbVersion,
    tolerance,
    verified_queries: verifiedQueries,
    comparedQueryCount: queriesOut.length,
    passedComparisonCount: verifiedQueries,
    failedComparisonCount: Math.max(0, queriesOut.length - verifiedQueries),
    milestones,
    timings: timingsPayload,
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
    sql_correctness_passed: sqlCorrectnessPassed,
    sql_correctness_status: sqlCorrectnessPassed ? 'PASS' : 'FAIL',
    measurement_valid: measurementCheck.ok,
    measurement_reasons: measurementCheck.reasons,
    status: sqlCorrectnessPassed && measurementCheck.ok ? 'PASS' : 'FAIL',
  }

  writeFileSync(resolve(opts.out), JSON.stringify(report, null, 2))
  console.log(
    `[phase25-worker:${opts.mode}] ${report.status} init=${report.timings.init_total_ms.toFixed(1)}ms ddl=${(ddl_load_ms ?? 0).toFixed(1)}ms sql=${total_sql_ms.toFixed(1)}ms verify=${total_verify_ms.toFixed(1)}ms maxRSS=${(resUsage.maxRSS / 1024).toFixed(1)}MiB queries=${queriesOut.length} verified=${verifiedQueries} failures=${failures.length}`,
  )
  process.exit(report.status === 'PASS' ? 0 : 1)
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  main().catch((err) => {
    console.error(err)
    process.exit(1)
  })
}
