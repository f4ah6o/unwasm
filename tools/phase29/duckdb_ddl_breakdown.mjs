#!/usr/bin/env node
/**
 * Phase 29 DuckDB DDL Sub-Stage Breakdown & Row-Scaling Diagnostic Tool.
 *
 * Separately times:
 *   - module_require_ms
 *   - engine_load_ms
 *   - runtime_init_ms
 *   - get_version_ms (explicitly timed to close the untimed gap at duckdb_sql_worker.mjs:775)
 *   - connect_ms
 *   - first_noop_sql_ms (cold binder/optimizer/JIT warmup)
 *   - Per row-count N (default: 100, 1000, 10000):
 *       - create_table_ms
 *       - begin_ms
 *       - insert_data_ms
 *       - commit_ms
 *       - type_conversion_fetch_ms
 *       - checksum verification (COUNT(*), SUM(l_quantity), SUM(l_extendedprice), sample rows)
 *   - ctas_lineitem_ms (exact LINEITEM_DDL at N=20000 matching duckdb_sql_worker.mjs)
 *   - Linear scaling fit (fixed_ms intercept + per_row_us slope + R^2)
 *
 * Node 18+ compatible (never uses import.meta.dirname).
 */
import { spawnSync } from 'node:child_process'
import { createRequire } from 'node:module'
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'
import { fileURLToPath, pathToFileURL } from 'node:url'
import {
  computeTimingAccounting,
  encodeValue,
  evaluateMeasurementValidity,
  extractTable,
  LINEITEM_DDL,
  SYNTH_ROWS,
} from '../phase25/duckdb_sql_worker.mjs'
export { computeTimingAccounting, evaluateMeasurementValidity }

const __dirname = dirname(fileURLToPath(import.meta.url))
export const SCHEMA_VERSION = 'unwasm-phase29-ddl-breakdown-v1'
export const DEFAULT_ROW_COUNTS = Object.freeze([100, 1000, 10000])

export function buildCreateTableSql(tableName) {
  return `CREATE TABLE ${tableName} (
    l_shipdate DATE,
    l_returnflag VARCHAR,
    l_linestatus VARCHAR,
    l_quantity DOUBLE,
    l_extendedprice DOUBLE,
    l_discount DOUBLE,
    l_tax DOUBLE
  )`
}

export function buildInsertSql(tableName, rowCount) {
  if (!Number.isInteger(rowCount) || rowCount < 0) {
    throw new Error(`Invalid rowCount: ${rowCount}`)
  }
  return `INSERT INTO ${tableName}
    SELECT
      CAST(DATE '1993-01-01' + CAST((i % 2200) AS INTEGER) AS DATE) AS l_shipdate,
      CASE WHEN i % 3 = 0 THEN 'A' WHEN i % 3 = 1 THEN 'N' ELSE 'R' END AS l_returnflag,
      CASE WHEN i % 2 = 0 THEN 'F' ELSE 'O' END AS l_linestatus,
      CAST((i % 50) + 1 AS DOUBLE) AS l_quantity,
      CAST((i % 1000) + 1 AS DOUBLE) AS l_extendedprice,
      CAST((i % 10) AS DOUBLE) / 100.0 AS l_discount,
      CAST((i % 5) AS DOUBLE) / 100.0 AS l_tax
    FROM range(${rowCount}) t(i)`
}

export function buildLineitemDdl(rowCount = SYNTH_ROWS) {
  if (rowCount === SYNTH_ROWS) return LINEITEM_DDL
  return `CREATE TABLE lineitem AS
  SELECT
    CAST(DATE '1993-01-01' + CAST((i % 2200) AS INTEGER) AS DATE) AS l_shipdate,
    CASE WHEN i % 3 = 0 THEN 'A' WHEN i % 3 = 1 THEN 'N' ELSE 'R' END AS l_returnflag,
    CASE WHEN i % 2 = 0 THEN 'F' ELSE 'O' END AS l_linestatus,
    CAST((i % 50) + 1 AS DOUBLE) AS l_quantity,
    CAST((i % 1000) + 1 AS DOUBLE) AS l_extendedprice,
    CAST((i % 10) AS DOUBLE) / 100.0 AS l_discount,
    CAST((i % 5) AS DOUBLE) / 100.0 AS l_tax
  FROM range(${rowCount}) t(i)`
}

export function summarizeSamples(values) {
  const clean = values.filter((v) => typeof v === 'number' && Number.isFinite(v)).sort((a, b) => a - b)
  if (clean.length === 0) {
    return { n: 0, min: null, median: null, p95: null, max: null, mean: null }
  }
  const n = clean.length
  const mid = Math.floor(n / 2)
  const median = n % 2 === 1 ? clean[mid] : (clean[mid - 1] + clean[mid]) / 2
  const p95Idx = Math.min(n - 1, Math.ceil(0.95 * n) - 1)
  const sum = clean.reduce((a, b) => a + b, 0)
  return {
    n,
    min: clean[0],
    median,
    p95: clean[p95Idx],
    max: clean[n - 1],
    mean: sum / n,
  }
}

/**
 * Ordinary least-squares linear fit: y_ms = fixed_ms + (per_row_us / 1000) * n
 */
export function fitLinearScaling(points) {
  const valid = (points ?? []).filter(
    (p) => p && typeof p.n === 'number' && Number.isFinite(p.n) && typeof p.ms === 'number' && Number.isFinite(p.ms),
  )
  if (valid.length < 2) {
    return { ok: false, count: valid.length, fixed_ms: null, per_row_us: null, r_squared: null }
  }
  const m = valid.length
  const meanX = valid.reduce((a, p) => a + p.n, 0) / m
  const meanY = valid.reduce((a, p) => a + p.ms, 0) / m
  let sxx = 0
  let sxy = 0
  let syy = 0
  for (const p of valid) {
    const dx = p.n - meanX
    const dy = p.ms - meanY
    sxx += dx * dx
    sxy += dx * dy
    syy += dy * dy
  }
  if (sxx === 0) {
    return { ok: false, count: m, fixed_ms: null, per_row_us: null, r_squared: null }
  }
  const slopeMsPerRow = sxy / sxx
  const interceptMs = meanY - slopeMsPerRow * meanX
  let sse = 0
  for (const p of valid) {
    const pred = interceptMs + slopeMsPerRow * p.n
    const err = p.ms - pred
    sse += err * err
  }
  const rSquared = syy === 0 ? 1 : Math.max(0, 1 - sse / syy)
  return {
    ok: true,
    count: m,
    fixed_ms: interceptMs,
    per_row_us: slopeMsPerRow * 1000,
    r_squared: rSquared,
  }
}

export function expectedChecksum(rowCount) {
  let sumQty = 0
  let sumPrice = 0
  for (let i = 0; i < rowCount; i++) {
    sumQty += (i % 50) + 1
    sumPrice += (i % 1000) + 1
  }
  return { row_count: rowCount, sum_qty: sumQty, sum_price: sumPrice }
}

export function verifyChecksumPayload(actual, expected, { relTol = 1e-9, absTol = 1e-9 } = {}) {
  const reasons = []
  if (!actual || typeof actual !== 'object') {
    return { ok: false, reasons: ['actual_missing'] }
  }
  if (actual.row_count !== expected.row_count) {
    reasons.push(`row_count_mismatch: actual=${actual.row_count} expected=${expected.row_count}`)
  }
  const checkFloat = (label, a, e) => {
    if (typeof e !== 'number' || !Number.isFinite(e)) {
      reasons.push(`${label}_expected_not_finite: expected=${e}`)
      return
    }
    if (typeof a !== 'number' || !Number.isFinite(a)) {
      reasons.push(`${label}_not_finite: actual=${a}`)
      return
    }
    if (Math.abs(a - e) > Math.max(absTol, relTol * Math.abs(e))) {
      reasons.push(`${label}_mismatch: actual=${a} expected=${e}`)
    }
  }
  checkFloat('sum_qty', actual.sum_qty, expected.sum_qty)
  checkFloat('sum_price', actual.sum_price, expected.sum_price)
  if (expected.sample_rows !== undefined) {
    const actualJson = JSON.stringify(actual.sample_rows ?? null)
    const expectedJson = JSON.stringify(expected.sample_rows)
    if (actualJson !== expectedJson) {
      reasons.push('sample_rows_mismatch')
    }
  }
  return { ok: reasons.length === 0, reasons }
}

function parseRowCounts(raw) {
  const parts = String(raw).split(',').map((s) => Number(s.trim()))
  if (parts.length === 0 || parts.some((n) => !Number.isInteger(n) || n <= 0)) {
    throw new Error(`Invalid --row-counts: ${raw}`)
  }
  return parts
}

function parseArgs(argv) {
  const opts = {
    mode: 'wasm',
    wasm: null,
    pkgDir: null,
    generated: null,
    split: null,
    oracleJson: null,
    out: null,
    rowCounts: [...DEFAULT_ROW_COUNTS],
    lineitemRows: SYNTH_ROWS,
    runs: 1,
    isChild: false,
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--mode') opts.mode = argv[++i]
    else if (a === '--wasm') opts.wasm = argv[++i]
    else if (a === '--pkg-dir') opts.pkgDir = argv[++i]
    else if (a === '--generated') opts.generated = argv[++i]
    else if (a === '--split') opts.split = argv[++i]
    else if (a === '--oracle-json') opts.oracleJson = argv[++i]
    else if (a === '--out') opts.out = argv[++i]
    else if (a === '--row-counts') opts.rowCounts = parseRowCounts(argv[++i])
    else if (a === '--lineitem-rows') opts.lineitemRows = Number(argv[++i])
    else if (a === '--runs') opts.runs = Number(argv[++i])
    else if (a === '--child') opts.isChild = true
    else throw new Error(`unknown option: ${a}`)
  }
  if (opts.mode !== 'wasm' && opts.mode !== 'generated') {
    throw new Error('--mode must be "wasm" or "generated"')
  }
  if (!opts.wasm || !opts.pkgDir) {
    throw new Error('--wasm and --pkg-dir are required')
  }
  if (!Number.isInteger(opts.runs) || opts.runs < 1) {
    throw new Error('--runs must be a positive integer')
  }
  if (opts.mode === 'generated' && (!opts.generated || !opts.split)) {
    throw new Error('--generated and --split are required for --mode generated')
  }
  return opts
}

function readSingleRowChecksum(conn, tableName) {
  const t0 = performance.now()
  const aggRes = conn.query(
    `SELECT count(*)::BIGINT AS row_count, sum(l_quantity)::DOUBLE AS sum_qty, sum(l_extendedprice)::DOUBLE AS sum_price FROM ${tableName}`,
  )
  const sampleRes = conn.query(`SELECT * FROM ${tableName} LIMIT 5`)
  const t1 = performance.now()
  const aggTbl = extractTable(aggRes)
  const sampleTbl = extractTable(sampleRes)
  const t2 = performance.now()
  const row = aggTbl.rows[0] ?? {}
  const rowCountRaw = row.row_count
  const rowCount =
    rowCountRaw && typeof rowCountRaw === 'object' && '$bigint' in rowCountRaw
      ? Number(rowCountRaw.$bigint)
      : Number(rowCountRaw)
  return {
    exec_ms: t1 - t0,
    fetch_ms: t2 - t1,
    checksum: {
      row_count: rowCount,
      sum_qty: Number(row.sum_qty),
      sum_price: Number(row.sum_price),
      sample_rows: sampleTbl.rows.map((r) => encodeValue(r)),
    },
  }
}

async function runSingleProcess(opts) {
  const wasmPath = resolve(opts.wasm)
  const require = createRequire(join(resolve(opts.pkgDir), 'package.json'))
  const oracle = opts.oracleJson && existsSync(resolve(opts.oracleJson))
    ? JSON.parse(readFileSync(resolve(opts.oracleJson), 'utf8'))
    : null

  const tStart = performance.now()
  const tReq0 = performance.now()
  const duckdb = require('@duckdb/duckdb-wasm/dist/duckdb-node-blocking.cjs')
  const module_require_ms = performance.now() - tReq0

  const tEng0 = performance.now()
  let engine = null
  if (opts.mode === 'generated') {
    const hostUrl = pathToFileURL(join(__dirname, '../duckdb_legacy_eh/emscripten-host.mjs')).href
    const { loadDuckDbEngine } = await import(hostUrl)
    engine = await loadDuckDbEngine(wasmPath, resolve(opts.generated), resolve(opts.split))
  }
  const engine_load_ms = performance.now() - tEng0

  const tInit0 = performance.now()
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
  const runtime_init_ms = performance.now() - tInit0

  // Explicitly timed! (Unlike duckdb_sql_worker.mjs:775 where getVersion() is untimed)
  const tVer0 = performance.now()
  const duckdb_version = typeof db.getVersion === 'function' ? db.getVersion() : null
  const get_version_ms = performance.now() - tVer0

  const tConn0 = performance.now()
  const conn = db.connect()
  const connect_ms = performance.now() - tConn0
  const wall_start_to_connect_ms = performance.now() - tStart

  const scaling = []
  const failures = []
  let first_noop_sql_ms = null
  let first_noop_fetch_ms = null
  let wall_start_to_first_sql_ms = null
  let total_verify_ms = 0
  let ctas_lineitem_ms = null
  let ctas_verify = null
  let teardown_ms = null

  try {
    // Cold SQL binder/optimizer/JIT warmup
    const tNoop0 = performance.now()
    const noopRes = conn.query('SELECT 1::INTEGER AS one')
    const tNoop1 = performance.now()
    const noopTbl = extractTable(noopRes)
    const tNoop2 = performance.now()
    first_noop_sql_ms = tNoop1 - tNoop0
    first_noop_fetch_ms = tNoop2 - tNoop1
    wall_start_to_first_sql_ms = tNoop2 - tStart
    if (noopTbl.row_count !== 1) {
      failures.push(`first_noop_sql row_count=${noopTbl.row_count}`)
    }

    // Separate CREATE TABLE, BEGIN, INSERT, COMMIT, type_conversion/fetch, and checksum verification
    for (const n of opts.rowCounts) {
      const tableName = `ddl_bench_${n}`
      const tCreate0 = performance.now()
      conn.query(buildCreateTableSql(tableName))
      const create_table_ms = performance.now() - tCreate0

      const tBegin0 = performance.now()
      conn.query('BEGIN TRANSACTION')
      const begin_ms = performance.now() - tBegin0

      const tIns0 = performance.now()
      conn.query(buildInsertSql(tableName, n))
      const insert_data_ms = performance.now() - tIns0

      const tCommit0 = performance.now()
      conn.query('COMMIT')
      const commit_ms = performance.now() - tCommit0

      const tV0 = performance.now()
      const chk = readSingleRowChecksum(conn, tableName)
      const oracleEntry = oracle?.scaling?.find((s) => s.row_count === n) ?? null
      const expected = oracleEntry ? oracleEntry.checksum : expectedChecksum(n)
      const verify = verifyChecksumPayload(chk.checksum, expected)
      const verify_ms = performance.now() - tV0
      total_verify_ms += verify_ms
      if (!verify.ok) {
        failures.push(`scale_${n}: ${verify.reasons.join('; ')}`)
      }

      scaling.push({
        row_count: n,
        create_table_ms,
        begin_ms,
        insert_data_ms,
        commit_ms,
        total_ddl_load_ms: create_table_ms + begin_ms + insert_data_ms + commit_ms,
        checksum_exec_ms: chk.exec_ms,
        type_conversion_fetch_ms: chk.fetch_ms,
        verify_ms,
        checksum: chk.checksum,
        verify,
      })
    }

    // Reproduce exact LINEITEM_DDL CTAS from tools/phase25/duckdb_sql_worker.mjs
    const tCtas0 = performance.now()
    conn.query(buildLineitemDdl(opts.lineitemRows))
    ctas_lineitem_ms = performance.now() - tCtas0
    const tCtasV0 = performance.now()
    const ctasChk = readSingleRowChecksum(conn, 'lineitem')
    const ctasExpected = oracle?.ctas_lineitem?.checksum ?? expectedChecksum(opts.lineitemRows)
    ctas_verify = verifyChecksumPayload(ctasChk.checksum, ctasExpected)
    const ctas_verify_ms = performance.now() - tCtasV0
    total_verify_ms += ctas_verify_ms
    if (!ctas_verify.ok) {
      failures.push(`ctas_lineitem: ${ctas_verify.reasons.join('; ')}`)
    }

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
      first_noop_sql_ms,
      first_noop_fetch_ms,
      ctas_lineitem_ms,
      total_verify_ms,
      teardown_ms: null,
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
    const sqlCorrectnessPassed = failures.length === 0
    const measurementCheck = evaluateMeasurementValidity(timingsPayload, {
      requiredKeys: [
        'module_require_ms',
        'engine_load_ms',
        'runtime_init_ms',
        'get_version_ms',
        'connect_ms',
        'wall_start_to_connect_ms',
        'first_noop_sql_ms',
        'ctas_lineitem_ms',
      ],
    })

    return {
      schema: SCHEMA_VERSION,
      mode: opts.mode,
      cold_or_warm: {
        first_noop_sql: 'cold',
        scaling_after_noop: 'warm',
        ctas_lineitem: 'warm',
      },
      timestamp_utc: new Date().toISOString(),
      node: process.version,
      v8: process.versions.v8,
      duckdb_version,
      sql_correctness_passed: sqlCorrectnessPassed,
      sql_correctness_status: sqlCorrectnessPassed ? 'PASS' : 'FAIL',
      measurement_valid: measurementCheck.ok,
      measurement_reasons: measurementCheck.reasons,
      status: sqlCorrectnessPassed && measurementCheck.ok ? 'PASS' : 'FAIL',
      timings: timingsPayload,
      scaling,
      linear_fit_insert: fitLinearScaling(scaling.map((s) => ({ n: s.row_count, ms: s.insert_data_ms }))),
      linear_fit_total_ddl: fitLinearScaling(scaling.map((s) => ({ n: s.row_count, ms: s.total_ddl_load_ms }))),
      ctas_lineitem: {
        row_count: opts.lineitemRows,
        ctas_lineitem_ms,
        checksum_exec_ms: ctasChk.exec_ms,
        type_conversion_fetch_ms: ctasChk.fetch_ms,
        checksum: ctasChk.checksum,
        verify: ctas_verify,
      },
      engine_calls: bindings?.calls ?? null,
      failures,
    }
  } finally {
    const tEnd0 = performance.now()
    try {
      conn.close()
    } catch {}
    teardown_ms = performance.now() - tEnd0
  }
}

export const REQUIRED_BREAKDOWN_TIMING_KEYS = Object.freeze([
  'module_require_ms',
  'engine_load_ms',
  'runtime_init_ms',
  'get_version_ms',
  'connect_ms',
  'wall_start_to_connect_ms',
  'first_noop_sql_ms',
  'ctas_lineitem_ms',
])

export function evaluateRunIntegrity(run) {
  if (!run || typeof run !== 'object') {
    return {
      sql_correctness_passed: false,
      measurement_valid: false,
      reasons: ['run_missing'],
      init_accounting: null,
    }
  }
  const sqlCorrectnessPassed =
    typeof run.sql_correctness_passed === 'boolean'
      ? run.sql_correctness_passed
      : Array.isArray(run.failures)
        ? run.failures.length === 0
        : run.status === 'PASS'
  const timings = run.timings ?? null
  const initAccounting =
    timings?.init_accounting ??
    (timings
      ? computeTimingAccounting({
          wallMs: timings.wall_start_to_connect_ms,
          components: {
            module_require_ms: timings.module_require_ms,
            engine_load_ms: timings.engine_load_ms,
            runtime_init_ms: timings.runtime_init_ms,
            get_version_ms: timings.get_version_ms,
            connect_ms: timings.connect_ms,
          },
        })
      : null)
  const measurementCheck = evaluateMeasurementValidity(
    timings ? { ...timings, init_accounting: initAccounting } : null,
    { requiredKeys: REQUIRED_BREAKDOWN_TIMING_KEYS },
  )
  const reasons = [...measurementCheck.reasons]
  if (run.measurement_valid === false && reasons.length === 0) {
    reasons.push(...(Array.isArray(run.measurement_reasons) && run.measurement_reasons.length > 0 ? run.measurement_reasons : ['measurement_marked_invalid']))
  }
  if (!sqlCorrectnessPassed) {
    reasons.push('sql_correctness_failed')
  }
  return {
    sql_correctness_passed: sqlCorrectnessPassed,
    measurement_valid: measurementCheck.ok && run.measurement_valid !== false,
    reasons,
    init_accounting: initAccounting,
  }
}

export function aggregateRuns(runs) {
  const keys = [
    'module_require_ms',
    'engine_load_ms',
    'runtime_init_ms',
    'get_version_ms',
    'connect_ms',
    'init_total_ms',
    'init_with_version_ms',
    'wall_start_to_connect_ms',
    'wall_start_to_first_sql_ms',
    'first_noop_sql_ms',
    'first_noop_fetch_ms',
    'ctas_lineitem_ms',
    'total_verify_ms',
  ]
  const evaluated = (runs ?? []).map((run, idx) => ({
    run_index: idx,
    run,
    check: evaluateRunIntegrity(run),
  }))
  const validEntries = evaluated.filter((e) => e.check.measurement_valid)
  const excludedEntries = evaluated.filter((e) => !e.check.measurement_valid)
  const validRuns = validEntries.map((e) => e.run)

  const timings = Object.fromEntries(
    keys.map((k) => [k, summarizeSamples(validRuns.map((r) => r.timings?.[k]))]),
  )
  const rowCounts = (validRuns[0] ?? runs[0])?.scaling?.map((s) => s.row_count) ?? []
  const scaling = rowCounts.map((n) => {
    const entries = validRuns.map((r) => r.scaling?.find((s) => s.row_count === n)).filter(Boolean)
    const allEntries = (runs ?? []).map((r) => r.scaling?.find((s) => s.row_count === n)).filter(Boolean)
    return {
      row_count: n,
      create_table_ms: summarizeSamples(entries.map((e) => e.create_table_ms)),
      begin_ms: summarizeSamples(entries.map((e) => e.begin_ms)),
      insert_data_ms: summarizeSamples(entries.map((e) => e.insert_data_ms)),
      commit_ms: summarizeSamples(entries.map((e) => e.commit_ms)),
      total_ddl_load_ms: summarizeSamples(entries.map((e) => e.total_ddl_load_ms)),
      checksum_exec_ms: summarizeSamples(entries.map((e) => e.checksum_exec_ms)),
      type_conversion_fetch_ms: summarizeSamples(entries.map((e) => e.type_conversion_fetch_ms)),
      all_verified: allEntries.length > 0 && allEntries.every((e) => e.verify?.ok),
    }
  })

  const sqlCorrectnessPassed =
    evaluated.length > 0 && evaluated.every((e) => e.check.sql_correctness_passed)
  const measurementValid =
    evaluated.length > 0 && evaluated.every((e) => e.check.measurement_valid)
  const allAccountingOk =
    evaluated.length > 0 && evaluated.every((e) => e.check.init_accounting?.ok === true)
  const excludedRuns = excludedEntries.map((e) => ({
    run_index: e.run_index,
    sql_correctness_passed: e.check.sql_correctness_passed,
    reasons: e.check.reasons,
    init_accounting: e.check.init_accounting,
  }))

  return {
    schema: SCHEMA_VERSION,
    mode: runs[0]?.mode ?? null,
    cold_or_warm: runs[0]?.cold_or_warm ?? {
      first_noop_sql: 'cold',
      scaling_after_noop: 'warm',
      ctas_lineitem: 'warm',
    },
    runs: runs.length,
    valid_run_count: validRuns.length,
    excluded_run_count: excludedRuns.length,
    node: process.version,
    duckdb_version: runs[0]?.duckdb_version ?? null,
    sql_correctness_passed: sqlCorrectnessPassed,
    sql_correctness_status: sqlCorrectnessPassed ? 'PASS' : 'FAIL',
    measurement_valid: measurementValid,
    all_passed: sqlCorrectnessPassed && measurementValid,
    accounting: {
      all_accounting_ok: allAccountingOk,
      valid_run_count: validRuns.length,
      excluded_run_count: excludedRuns.length,
      per_run: evaluated.map((e) => ({
        run_index: e.run_index,
        measurement_valid: e.check.measurement_valid,
        reasons: e.check.reasons,
        init_accounting: e.check.init_accounting,
      })),
      excluded_runs: excludedRuns,
    },
    excluded_runs: excludedRuns,
    timings,
    scaling,
    linear_fit_insert_median: fitLinearScaling(
      scaling.map((s) => ({ n: s.row_count, ms: s.insert_data_ms.median })),
    ),
    linear_fit_total_ddl_median: fitLinearScaling(
      scaling.map((s) => ({ n: s.row_count, ms: s.total_ddl_load_ms.median })),
    ),
    raw_runs: runs,
  }
}

async function main() {
  const opts = parseArgs(process.argv.slice(2))
  if (opts.runs > 1 && !opts.isChild) {
    const selfPath = fileURLToPath(import.meta.url)
    const runs = []
    for (let i = 0; i < opts.runs; i++) {
      const childArgs = [
        selfPath,
        '--child',
        '--mode', opts.mode,
        '--wasm', opts.wasm,
        '--pkg-dir', opts.pkgDir,
        '--row-counts', opts.rowCounts.join(','),
        '--lineitem-rows', String(opts.lineitemRows),
      ]
      if (opts.generated) childArgs.push('--generated', opts.generated)
      if (opts.split) childArgs.push('--split', opts.split)
      if (opts.oracleJson) childArgs.push('--oracle-json', opts.oracleJson)
      const res = spawnSync(process.execPath, childArgs, {
        encoding: 'utf8',
        maxBuffer: 64 * 1024 * 1024,
      })
      if (res.status !== 0) {
        throw new Error(`child run ${i + 1} failed (exit ${res.status}):\n${res.stderr}`)
      }
      runs.push(JSON.parse(res.stdout))
    }
    const agg = aggregateRuns(runs)
    const outText = JSON.stringify({ ...agg, raw_runs: runs }, null, 2) + '\n'
    if (opts.out) writeFileSync(resolve(opts.out), outText, 'utf8')
    else process.stdout.write(outText)
    process.exit(agg.all_passed ? 0 : 1)
  }

  const single = await runSingleProcess(opts)
  const outText = JSON.stringify(single, null, 2) + '\n'
  if (opts.out) writeFileSync(resolve(opts.out), outText, 'utf8')
  else process.stdout.write(outText)
  process.exit(single.status === 'PASS' ? 0 : 1)
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  main().catch((err) => {
    console.error(err)
    process.exit(1)
  })
}
