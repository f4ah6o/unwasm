import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'
import {
  buildCreateTableSql,
  buildInsertSql,
  buildLineitemDdl,
  computeTimingAccounting,
  DEFAULT_ROW_COUNTS,
  expectedChecksum,
  fitLinearScaling,
  summarizeSamples,
  verifyChecksumPayload,
} from './duckdb_ddl_breakdown.mjs'
import { LINEITEM_DDL, SYNTH_ROWS } from '../phase25/duckdb_sql_worker.mjs'

const __dirname = dirname(fileURLToPath(import.meta.url))

test('buildLineitemDdl matches worker LINEITEM_DDL for default SYNTH_ROWS', () => {
  assert.equal(buildLineitemDdl(SYNTH_ROWS), LINEITEM_DDL)
  assert.match(buildLineitemDdl(500), /FROM range\(500\) t\(i\)/)
})

test('buildCreateTableSql and buildInsertSql generate valid SQL', () => {
  const createSql = buildCreateTableSql('ddl_bench_100')
  assert.match(createSql, /CREATE TABLE ddl_bench_100/)
  assert.match(createSql, /l_shipdate DATE/)
  assert.match(createSql, /l_tax DOUBLE/)

  const insertSql = buildInsertSql('ddl_bench_100', 100)
  assert.match(insertSql, /INSERT INTO ddl_bench_100/)
  assert.match(insertSql, /FROM range\(100\) t\(i\)/)

  assert.throws(() => buildInsertSql('ddl_bench_bad', -1), /Invalid rowCount/)
  assert.throws(() => buildInsertSql('ddl_bench_bad', 1.5), /Invalid rowCount/)
})

test('default row counts include 100, 1000, 10000', () => {
  assert.deepEqual([...DEFAULT_ROW_COUNTS], [100, 1000, 10000])
})

test('expectedChecksum and verifyChecksumPayload validate exact & float fields', () => {
  const e100 = expectedChecksum(100)
  assert.equal(e100.row_count, 100)
  // sum_{i=0}^{99} ((i % 50) + 1) = 2 * (50 * 51 / 2) = 2550
  assert.equal(e100.sum_qty, 2550)
  // sum_{i=0}^{99} (i + 1) = 5050
  assert.equal(e100.sum_price, 5050)

  assert.equal(verifyChecksumPayload(e100, e100).ok, true)
  const badRow = verifyChecksumPayload({ ...e100, row_count: 99 }, e100)
  assert.equal(badRow.ok, false)
  assert.match(badRow.reasons[0], /row_count_mismatch/)

  const badSum = verifyChecksumPayload({ ...e100, sum_qty: 2549 }, e100)
  assert.equal(badSum.ok, false)
  assert.match(badSum.reasons[0], /sum_qty_mismatch/)

  const badSample = verifyChecksumPayload(
    { ...e100, sample_rows: [{ a: 1 }] },
    { ...e100, sample_rows: [{ a: 2 }] },
  )
  assert.equal(badSample.ok, false)
  assert.match(badSample.reasons[0], /sample_rows_mismatch/)
})

test('fitLinearScaling recovers fixed intercept and per-row slope', () => {
  // y = 12.5 ms + 0.004 ms/row (4 us/row)
  const fit = fitLinearScaling([
    { n: 100, ms: 12.9 },
    { n: 1000, ms: 16.5 },
    { n: 10000, ms: 52.5 },
  ])
  assert.equal(fit.ok, true)
  assert.ok(Math.abs(fit.fixed_ms - 12.5) < 1e-9)
  assert.ok(Math.abs(fit.per_row_us - 4.0) < 1e-9)
  assert.ok(Math.abs(fit.r_squared - 1.0) < 1e-9)

  assert.equal(fitLinearScaling([{ n: 100, ms: 1 }]).ok, false)
})

test('summarizeSamples computes median, min, p95, max, mean', () => {
  const s = summarizeSamples([50, 10, 30, 20, 40])
  assert.equal(s.n, 5)
  assert.equal(s.min, 10)
  assert.equal(s.median, 30)
  assert.equal(s.max, 50)
  assert.equal(s.mean, 30)
  assert.equal(s.p95, 50)

  const empty = summarizeSamples([])
  assert.equal(empty.n, 0)
  assert.equal(empty.median, null)
})

test('computeTimingAccounting passes on balanced wall clock and detects double-counting or unattributed gaps', () => {
  const balanced = computeTimingAccounting({
    wallMs: 100.5,
    components: {
      module_require_ms: 10,
      engine_load_ms: 20,
      runtime_init_ms: 50,
      get_version_ms: 15,
      connect_ms: 5,
    },
    toleranceMs: 5.0,
  })
  assert.equal(balanced.ok, true)
  assert.equal(balanced.double_counting_detected, false)
  assert.equal(balanced.unattributed_exceeded, false)
  assert.equal(balanced.sum_ms, 100)

  const doubleCounted = computeTimingAccounting({
    wallMs: 100,
    components: { a: 70, b: 60 },
    toleranceMs: 5.0,
  })
  assert.equal(doubleCounted.ok, false)
  assert.equal(doubleCounted.double_counting_detected, true)
  assert.equal(doubleCounted.double_counted_ms, 30)

  const unattributed = computeTimingAccounting({
    wallMs: 4300,
    components: { module_require_ms: 50, runtime_init_ms: 80, connect_ms: 2 },
    toleranceMs: 5.0,
  })
  assert.equal(unattributed.ok, false)
  assert.equal(unattributed.unattributed_exceeded, true)
  assert.ok(unattributed.unattributed_ms > 4000)
})

test('duckdb_sql_worker.mjs preserves getVersion() while recording get_version_ms and wall-clock spans', () => {
  const src = readFileSync(join(__dirname, '../phase25/duckdb_sql_worker.mjs'), 'utf8')
  assert.ok(src.includes('db.getVersion()'), 'must not remove db.getVersion()')
  assert.ok(src.includes('get_version_ms'), 'must independently time get_version_ms')
  assert.ok(src.includes('init_total_ms: module_require_ms + engine_load_ms + runtime_init_ms + connect_ms'))
  assert.ok(src.includes('wall_start_to_connect_ms'))
  assert.ok(src.includes('wall_start_to_first_sql_ms'))
  assert.ok(src.includes('total_warmup_ms'))
  assert.ok(src.includes('init_accounting'))
})

