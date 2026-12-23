import test from 'node:test'
import assert from 'node:assert/strict'
import {
  aggregateProfile,
  classifyHotspot,
  formatBytes,
  judgeResult,
  parseCliApplied,
  parseTimeOutput,
  ratio,
  sha256Hex,
  summarize,
} from './lib.mjs'
import { FIXTURES, manifest, verifyBuffer } from './fixtures.mjs'

test('summarize returns interpolated quartiles and ignores non-finite values', () => {
  const s = summarize([5, 1, 3, 2, 4, NaN, Infinity])
  assert.equal(s.n, 5)
  assert.equal(s.min, 1)
  assert.equal(s.median, 3)
  assert.equal(s.p25, 2)
  assert.equal(s.p75, 4)
  assert.equal(s.mean, 3)
  assert.equal(s.variance, 2.5)
  assert.ok(Math.abs(s.stddev - Math.sqrt(2.5)) < 1e-9)
  assert.deepEqual(summarize([]), { n: 0, min: null, p25: null, median: null, p75: null, p95: null, max: null, mean: null, variance: null, stddev: null })
})

test('parseTimeOutput parses macOS /usr/bin/time -l output', () => {
  const text = [
    '        1.23 real         1.00 user         0.20 sys',
    '          123456789  maximum resident set size',
    '                  0  average shared memory size',
  ].join('\n')
  assert.deepEqual(parseTimeOutput(text), {
    wall_ms: 1230,
    user_ms: 1000,
    sys_ms: 200,
    max_rss_bytes: 123456789,
  })
})

test('parseTimeOutput parses GNU /usr/bin/time -v output', () => {
  const text = [
    '\tElapsed (wall clock) time (h:mm:ss or m:ss): 1:02.50',
    '\tUser time (seconds): 60.10',
    '\tSystem time (seconds): 1.20',
    '\tMaximum resident set size (kbytes): 2048',
  ].join('\n')
  assert.deepEqual(parseTimeOutput(text), {
    wall_ms: 62500,
    user_ms: 60100,
    sys_ms: 1200,
    max_rss_bytes: 2048 * 1024,
  })
})

test('parseTimeOutput leaves missing fields null instead of guessing', () => {
  assert.deepEqual(parseTimeOutput('not time output'), {
    wall_ms: null,
    user_ms: null,
    sys_ms: null,
    max_rss_bytes: null,
  })
})

test('classifyHotspot maps requested mechanism buckets', () => {
  const cases = [
    ['BigInt.asUintN', 'bigint'],
    ['BigInt', 'bigint'],
    ['DataView.getBigInt64', 'dataview'],
    ['check_v128', 'bounds_check'],
    ['mem_addr', 'bounds_check'],
    ['i32x4.extract_lane', 'simd_helper'],
    ['f32x4_add', 'simd_helper'],
    ['Array.prototype.push', 'allocation'],
    ['malloc', 'allocation'],
    ['call_indirect', 'indirect_call'],
    ['fn_sig_3', 'indirect_call'],
    ['wasm_state_step', 'state_machine'],
    ['(garbage collector)', 'gc'],
    ['Deoptimizer::Deoptimize', 'deopt'],
    ['f_123', 'generated_body'],
    ['_M0FP34test7hashmix10chunk__0004f__0', 'generated_body'],
    ['rt.mem.load_i32', 'runtime'],
    ['totally_unknown_helper', 'other'],
    ['(idle)', 'idle'],
  ]
  for (const [fn, expected] of cases) {
    assert.equal(classifyHotspot({ functionName: fn, url: 'file:///chunk_001.mjs' }), expected, fn)
  }
})

test('aggregateProfile sums self time by function and category', () => {
  const profile = {
    nodes: [
      { id: 1, callFrame: { functionName: 'BigInt.asUintN', url: '' } },
      { id: 2, callFrame: { functionName: 'f_12', url: 'chunk_000.mjs' } },
      { id: 3, callFrame: { functionName: '(garbage collector)', url: '' } },
    ],
    samples: [1, 2, 2, 3],
    timeDeltas: [100, 200, 100, 50],
  }
  const agg = aggregateProfile(profile)
  assert.equal(agg.total_us, 450)
  assert.equal(agg.categories.bigint.self_us, 100)
  assert.equal(agg.categories.generated_body.self_us, 300)
  assert.equal(agg.categories.gc.self_us, 50)
  assert.equal(agg.functions[0].function, 'f_12')
  assert.equal(agg.functions[0].self_us, 300)
  assert.ok(Math.abs(agg.functions[0].percent - 66.6667) < 0.01)
})

test('aggregateProfile tolerates an empty profile', () => {
  const agg = aggregateProfile({})
  assert.equal(agg.total_us, 0)
  assert.deepEqual(agg.categories, {})
  assert.deepEqual(agg.functions, [])
})

test('parseCliApplied reads ssa_simplify counters and returns null when absent', () => {
  assert.deepEqual(parseCliApplied('x ssa_simplify=[addr=4,bce=1,demand-i64=3] y'), { addr: 4, bce: 1, 'demand-i64': 3 })
  assert.equal(parseCliApplied('no counters here'), null)
})

test('judgeResult only accepts checksums matching the oracle and candidate', () => {
  assert.equal(judgeResult({ checksum: 7, expected: 7, candidate: 7 }), true)
  assert.equal(judgeResult({ checksum: 7, expected: 7, candidate: 8 }), false)
  assert.equal(judgeResult({ checksum: 7, expected: 6, candidate: 7 }), false)
})

test('ratio and formatBytes handle edge values', () => {
  assert.equal(ratio(5, 10), 0.5)
  assert.equal(ratio(5, 0), null)
  assert.equal(formatBytes(512), '512 B')
  assert.equal(formatBytes(2048), '2.0 KiB')
  assert.equal(formatBytes(3 * 1024 * 1024), '3.0 MiB')
  assert.equal(formatBytes(undefined), '-')
})

test('fixture manifest pins hashes, sizes and licenses for real-world inputs', () => {
  const m = manifest()
  assert.equal(m['duckdb-base'].sha256, '76be1121c0115a2fc5b383541c037d4d5ac379c1564e0d0ddc2b9d6fabe89119')
  assert.equal(m['duckdb-base'].bytes, 33733211)
  assert.match(m['duckdb-base'].license, /MIT/)
  assert.equal(m['sqlite3'].sha256, '179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5')
  assert.match(m['sqlite3'].license, /Apache-2\.0/)
  assert.equal(m['unkernel-up'].sha256, '00c447f7a6ff672b773d002b7e917982f436cf188a5a858f680d78798e084b69')
  assert.equal(m['unkernel-up'].bytes, 11081691)
  assert.match(m['unkernel-up'].license, /GPL-2\.0/)
  for (const f of Object.values(FIXTURES)) {
    assert.match(f.source, /^https:\/\//)
    assert.match(f.sha256, /^[0-9a-f]{64}$/)
    assert.ok(f.version.length > 0)
  }
})

test('verifyBuffer rejects wrong bytes and accepts the pinned digest', () => {
  const fixture = { sha256: sha256Hex(Buffer.from('abc')), bytes: 3 }
  assert.equal(verifyBuffer(Buffer.from('abc'), fixture).ok, true)
  assert.equal(verifyBuffer(Buffer.from('abd'), fixture).ok, false)
  assert.equal(verifyBuffer(Buffer.from('abcd'), fixture).ok, false)
})
