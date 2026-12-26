import test from 'node:test'
import assert from 'node:assert/strict'
import {
  compareEncodedValues,
  encodeValue,
  verifyQueryAgainstOracle,
} from './duckdb_sql_worker.mjs'
import {
  analyzeCpuProfile,
  classifyPhase25Hotspot,
  extractWasmFuncHint,
} from './profile_classify.mjs'

test('encodeValue and compareEncodedValues preserve NULL, BIGINT, DECIMAL TypedArray, and ordering', () => {
  const dec = new Uint32Array([123456800, 0, 0, 0])
  const a = encodeValue({ k: 1, n: null, b: 9007199254740995n, d: dec })
  const b = encodeValue({ k: 1, n: null, b: 9007199254740995n, d: new Uint32Array([123456800, 0, 0, 0]) })
  const c = encodeValue({ k: 1, n: null, b: 9007199254740996n, d: dec })
  assert.equal(compareEncodedValues(a, b), true)
  assert.equal(compareEncodedValues(a, c), false)
  assert.equal(compareEncodedValues([{ x: 2 }, { x: 1 }], [{ x: 1 }, { x: 2 }]), false)
})

test('verifyQueryAgainstOracle checks column types, row counts, and float tolerance', () => {
  const oracle = {
    fields: [{ name: 'revenue', type: 'Float64', nullable: true }],
    row_count: 1,
    rows: [{ revenue: 12345.6789 }],
  }
  const withinTol = {
    fields: [{ name: 'revenue', type: 'Float64', nullable: true }],
    row_count: 1,
    rows: [{ revenue: 12345.6789000001 }],
  }
  const wrongType = {
    fields: [{ name: 'revenue', type: 'Int64', nullable: true }],
    row_count: 1,
    rows: [{ revenue: 12345.6789 }],
  }
  assert.equal(verifyQueryAgainstOracle(withinTol, oracle, { approx: true }).ok, true)
  assert.equal(verifyQueryAgainstOracle(withinTol, oracle, { approx: false }).ok, false)
  assert.equal(verifyQueryAgainstOracle(wrongType, oracle, { approx: true }).ok, false)
})

test('classifyPhase25Hotspot classifies Phase 25 buckets and extracts Wasm func hints', () => {
  assert.equal(classifyPhase25Hotspot({ functionName: '(garbage collector)' }), 'gc')
  assert.equal(classifyPhase25Hotspot({ functionName: 'getBigInt64' }), 'dataview')
  assert.equal(classifyPhase25Hotspot({ functionName: 'BigInt.asIntN' }), 'bigint')
  assert.equal(classifyPhase25Hotspot({ functionName: 'check_bytes' }), 'bounds_check')
  assert.equal(classifyPhase25Hotspot({ functionName: 'call_indirect_0' }), 'indirect_call')
  assert.equal(classifyPhase25Hotspot({ functionName: 'legacy_eh_throw' }), 'eh')
  assert.equal(classifyPhase25Hotspot({ functionName: 'memory_copy' }), 'memcpy')
  assert.equal(classifyPhase25Hotspot({ functionName: 'audit$duckdb$chunk_0$f_1234' }), 'generated_wasm_func')
  assert.equal(extractWasmFuncHint('audit$duckdb$chunk_0$f_1234'), 1234)
})

test('analyzeCpuProfile aggregates top functions and categories', () => {
  const prof = {
    nodes: [
      { id: 1, callFrame: { functionName: '(idle)', url: '' } },
      { id: 2, callFrame: { functionName: 'audit$duckdb$chunk_0$f_42', url: 'file:///split/chunk_0.mjs', lineNumber: 10 } },
      { id: 3, callFrame: { functionName: 'getInt32', url: '' } },
    ],
    samples: [1, 2, 2, 3],
    timeDeltas: [1000, 5000, 3000, 2000],
  }
  const summary = analyzeCpuProfile(prof, { limit: 10 })
  assert.equal(summary.top_functions[0].function, 'audit$duckdb$chunk_0$f_42')
  assert.equal(summary.top_functions[0].wasm_func_index, 42)
  assert.equal(summary.top_functions[0].category, 'generated_wasm_func')
  assert.equal(summary.categories.generated_wasm_func.self_ms, 8)
  assert.equal(summary.categories.dataview.self_ms, 2)
})
