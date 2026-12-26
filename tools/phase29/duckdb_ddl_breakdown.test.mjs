import assert from 'node:assert/strict'
import test from 'node:test'
import {
  buildCreateTableSql,
  buildInsertSql,
  buildLineitemDdl,
  DEFAULT_ROW_COUNTS,
  expectedChecksum,
  fitLinearScaling,
  summarizeSamples,
  verifyChecksumPayload,
} from './duckdb_ddl_breakdown.mjs'
import { LINEITEM_DDL, SYNTH_ROWS } from '../phase25/duckdb_sql_worker.mjs'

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
