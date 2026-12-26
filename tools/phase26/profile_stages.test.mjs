#!/usr/bin/env node
import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import inspector from 'node:inspector'
import test from 'node:test'
import {
  buildSymbolMap,
  parseWasmNameSection,
  resolveSymbol,
} from './symbol_map.mjs'
import {
  STAGE_NAMES,
  STAGE_BOUNDARY_RULE,
  StageTracker,
  analyzeStageAlignedProfile,
  monotonicNowUs,
  validateAndNormalizeStageRanges,
  validateCpuProfile,
  analyzeCpuProfileTree,
  formatMarkdownReport,
  parseV8DeoptTrace,
  parseV8GcTrace,
  parseV8OptTrace,
  probeV8Flags,
} from './profile_stages.mjs'

function encodeU32Leb(val) {
  const out = []
  let v = val >>> 0
  do {
    let b = v & 0x7f
    v >>>= 7
    if (v !== 0) b |= 0x80
    out.push(b)
  } while (v !== 0)
  return out
}

function makeWasmWithNameSection(entries) {
  const nameBody = []
  nameBody.push(...encodeU32Leb(entries.length))
  for (const [idx, name] of entries) {
    const nb = [...Buffer.from(name, 'utf8')]
    nameBody.push(...encodeU32Leb(idx), ...encodeU32Leb(nb.length), ...nb)
  }
  const sub = [1, ...encodeU32Leb(nameBody.length), ...nameBody]
  const sectionName = [...Buffer.from('name', 'utf8')]
  const customPayload = [...encodeU32Leb(sectionName.length), ...sectionName, ...sub]
  const header = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00]
  const section = [0x00, ...encodeU32Leb(customPayload.length), ...customPayload]
  return new Uint8Array([...header, ...section])
}

test('parseWasmNameSection extracts function names from custom name section', () => {
  const wasm = makeWasmWithNameSection([
    [12, 'duckdb_query_exec'],
    [42, 'sqlite3_step'],
  ])
  const names = parseWasmNameSection(wasm)
  assert.equal(names[12], 'duckdb_query_exec')
  assert.equal(names[42], 'sqlite3_step')
  assert.equal(names[99], undefined)
})

test('buildSymbolMap resolves minified names, exports, register_chunk, and is side-effect-free', () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-p26-sym-'))
  try {
    const genDir = join(root, 'gen')
    const splitDir = join(root, 'split')
    mkdirSync(join(genDir, 'chunk_000'), { recursive: true })
    mkdirSync(join(genDir, 'boot'), { recursive: true })
    mkdirSync(splitDir, { recursive: true })

    writeFileSync(
      join(genDir, 'chunk_000', 'funcs.mbt'),
      [
        '// wasm func #12:',
        '// ssa: duckdb_exec_loop',
        'pub fn f_0(rt : Runtime) -> Unit {',
        '  ignore(rt)',
        '}',
        '',
        '// wasm func #15: helper_hash',
        'pub fn f_1(rt : Runtime, x : Int) -> Int {',
        '  x',
        '}',
        '',
      ].join('\n'),
    )
    writeFileSync(
      join(genDir, 'w2m_meta.json'),
      JSON.stringify({
        chunkAssigns: [
          ['fn_sig_0', 0, 'chunk_000', 'f_0'],
          ['fn_sig_1', 3, 'chunk_000', 'f_1'],
        ],
      }),
    )
    const jsPath = join(splitDir, 'chunk_000.mjs')
    const jsContent = [
      'function $aZ(rt){',
      '  let a=1;',
      '  return a+2;',
      '}',
      'function $cZ(rt,x){return x^0x55;}',
      'function register_chunk(rt){rt.fn_sig_1[3]=$cZ;}',
      'export{$aZ as f_0,register_chunk};',
      '',
    ].join('\n')
    writeFileSync(jsPath, jsContent)

    const wasmPath = join(root, 'mod.wasm')
    writeFileSync(wasmPath, makeWasmWithNameSection([[12, 'duckdb_exec_loop']]))

    const symMap = buildSymbolMap({ generatedDir: genDir, splitDir, wasmPath })

    // Verify production JS was not modified
    assert.equal(readFileSync(jsPath, 'utf8'), jsContent)

    // Minified name via export {$aZ as f_0}
    const r0 = resolveSymbol(symMap, { functionName: '$aZ', url: 'file:///tmp/split/chunk_000.mjs' })
    assert.ok(r0)
    assert.equal(r0.wasm_func_index, 12)
    assert.equal(r0.wasm_name, 'duckdb_exec_loop')
    assert.equal(r0.chunk, 'chunk_000')
    assert.equal(r0.fn_name, 'f_0')
    assert.equal(r0.mbt_file, 'chunk_000/funcs.mbt')
    assert.equal(r0.mbt_line, 3)
    assert.equal(r0.line_count, 4)
    assert.ok(r0.byte_size > 20)

    // Minified name via register_chunk + w2m_meta.json chunkAssigns
    const r1 = resolveSymbol(symMap, { functionName: '$cZ', url: 'file:///tmp/split/chunk_000.mjs' })
    assert.ok(r1)
    assert.equal(r1.wasm_func_index, 15)
    assert.equal(r1.wasm_name, 'helper_hash')
    assert.equal(r1.fn_name, 'f_1')
    assert.equal(r1.sig, 'fn_sig_1')
    assert.equal(r1.slot, 3)

    // Unminified mangled MoonBit name
    const r2 = resolveSymbol(symMap, { functionName: '_M0FP10test10chunk__0004f__1', url: '' })
    assert.ok(r2)
    assert.equal(r2.wasm_func_index, 15)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('probeV8Flags detects supported flags on current Node runtime', () => {
  const probed = probeV8Flags()
  assert.equal(probed.node_version, process.version)
  assert.equal(typeof probed.supported['--trace-opt'], 'boolean')
  assert.equal(typeof probed.supported['--trace-deopt'], 'boolean')
  assert.equal(typeof probed.supported['--trace-gc'], 'boolean')
  assert.equal(probed.supported['--trace-opt'], true)
  assert.equal(probed.supported['--trace-deopt'], true)
  assert.equal(probed.supported['--trace-gc'], true)
  assert.ok(Array.isArray(probed.recommended_flags))
})

test('V8 opt, deopt, and GC trace parsers extract structured annotations', () => {
  const optText = [
    '[marking 0x1a2b <JSFunction $aZ (sfi = 0x3c4d)> for optimization to TURBOFAN, ConcurrencyMode::kConcurrent]',
    '[completed optimizing 0x1a2b <JSFunction $aZ (sfi = 0x3c4d)> (target TURBOFAN) - took 0.123, 1.456, 0.089 ms]',
    '[disabled optimization for 0x2222 <JSFunction slow_fn (sfi = 0x3333)>, reason: optimization disabled]',
  ].join('\n')
  const opt = parseV8OptTrace(optText)
  assert.equal(opt.by_function.$aZ.status, 'turbofan')
  assert.deepEqual(opt.by_function.$aZ.tiers, ['turbofan'])
  assert.equal(opt.by_function.$aZ.completed, 1)
  assert.equal(opt.by_function.slow_fn.status, 'disabled')

  const deoptText = [
    '[bailout (kind: deopt-eager, reason: wrong map): begin. deoptimizing 0x1a2b <JSFunction $aZ (sfi = 0x3c4d)>, opt id 7, bytecode offset 42]',
    '[bailout (kind: deopt-soft, reason: Insufficient type feedback for call): begin. deoptimizing 0x1a2b <JSFunction $aZ (sfi = 0x3c4d)>, opt id 8, bytecode offset 50]',
  ].join('\n')
  const deopt = parseV8DeoptTrace(deoptText)
  assert.equal(deopt.total_deopts, 2)
  assert.equal(deopt.by_function.$aZ.count, 2)
  assert.deepEqual(deopt.by_function.$aZ.reasons, ['wrong map', 'Insufficient type feedback for call'])

  const gcText = [
    '[12345:0x1000]      102 ms: Scavenge 12.4 (24.5) -> 8.1 (24.5) MB, 1.2 / 0.0 ms  (average mu = 0.99)',
    '[12345:0x1000]      250 ms: Mark-sweep 18.0 (32.0) -> 10.2 (32.0) MB, 4.5 / 0.1 ms  (average mu = 0.95)',
  ].join('\n')
  const gc = parseV8GcTrace(gcText)
  assert.equal(gc.count, 2)
  assert.ok(Math.abs(gc.total_pause_ms - 5.7) < 1e-6)
  assert.equal(gc.by_type.Scavenge.count, 1)
  assert.equal(gc.by_type['Mark-sweep'].count, 1)
})

test('analyzeCpuProfileTree computes self + inclusive time (recursion-safe) and stage separation', () => {
  // Call tree: (root) -> driver -> $aZ (recursive) -> $aZ -> get data
  const profile = {
    nodes: [
      { id: 1, callFrame: { functionName: '(root)', url: '' }, children: [2] },
      { id: 2, callFrame: { functionName: 'driver', url: 'bench.mjs', lineNumber: 10 }, children: [3] },
      { id: 3, callFrame: { functionName: '$aZ', url: 'file:///split/chunk_000.mjs', lineNumber: 1 }, children: [4] },
      { id: 4, callFrame: { functionName: '$aZ', url: 'file:///split/chunk_000.mjs', lineNumber: 1 }, children: [5] },
      { id: 5, callFrame: { functionName: 'get data', url: 'tools/duckdb_legacy_eh/emscripten-core.mjs', lineNumber: 147 }, children: [] },
    ],
    // Sample times: [0..1000) in runtime_init, [1000..4000) in sql_exec
    samples: [2, 4, 5],
    timeDeltas: [1000, 1500, 2000],
  }

  const optTrace = parseV8OptTrace('[completed optimizing 0x1 <JSFunction $aZ (sfi = 0x2)> (target TURBOFAN)]')
  const deoptTrace = parseV8DeoptTrace('[bailout (kind: deopt-eager, reason: wrong map): begin. deoptimizing 0x1 <JSFunction $aZ (sfi = 0x2)>]')
  const stageRanges = [
    { name: 'runtime_init', start_us: 0, end_us: 1000 },
    { name: 'sql_exec', start_us: 1000, end_us: 5000 },
  ]

  const report = analyzeCpuProfileTree(profile, {
    limit: 30,
    optTrace,
    deoptTrace,
    stageRanges,
  })

  assert.equal(report.total_ms, 4.5)
  const byName = Object.fromEntries(report.top_functions.map((f) => [f.function, f]))

  // get data: self 2.0ms, inclusive 2.0ms
  assert.equal(byName['get data'].self_ms, 2.0)
  assert.equal(byName['get data'].inclusive_ms, 2.0)
  assert.ok(byName['get data'].annotations.includes('memory_accessor'))

  // $aZ: self 1.5ms, inclusive 3.5ms (NOT double-counted for recursive sample #4!)
  assert.equal(byName.$aZ.self_ms, 1.5)
  assert.equal(byName.$aZ.inclusive_ms, 3.5)
  assert.equal(byName.$aZ.self_hits, 1)
  assert.equal(byName.$aZ.inclusive_hits, 2)
  assert.equal(byName.$aZ.opt_status, 'turbofan')
  assert.equal(byName.$aZ.deopt_count, 1)
  assert.ok(byName.$aZ.annotations.includes('deoptimized'))
  assert.ok(byName.$aZ.annotations.includes('polymorphic_site'))

  // driver: self 1.0ms, inclusive 4.5ms
  assert.equal(byName.driver.self_ms, 1.0)
  assert.equal(byName.driver.inclusive_ms, 4.5)

  // Stage separation
  assert.equal(report.stages.runtime_init.total_ms, 1.0)
  assert.equal(report.stages.sql_exec.total_ms, 3.5)
  assert.equal(report.stages.sql_exec.sample_count, 2)

  // Markdown output contains table headers and top function
  const md = formatMarkdownReport(report)
  assert.ok(md.includes('## Stages'))
  assert.ok(md.includes('get data'))
  assert.ok(md.includes('sql_exec'))
})

test('StageTracker records ordered microsecond ranges for canonical stages', () => {
  const tracker = new StageTracker(1000)
  for (const name of STAGE_NAMES) {
    tracker.start(name)
    tracker.end(name)
  }
  const ranges = tracker.toRanges()
  assert.equal(ranges.length, STAGE_NAMES.length)
  for (let i = 0; i < STAGE_NAMES.length; i++) {
    assert.equal(ranges[i].name, STAGE_NAMES[i])
    assert.ok(ranges[i].end_us >= ranges[i].start_us)
  }
})


function makeSyntheticProfile({ startTime = 0, endTime = 100000, samples = [1, 1], timeDeltas = [50000, 50000] } = {}) {
  return {
    nodes: [{ id: 1, callFrame: { functionName: 'hot', scriptId: '1', url: 'chunk_000.mjs', lineNumber: 10, columnNumber: 2 } }],
    startTime,
    endTime,
    samples,
    timeDeltas,
  }
}

test('P1 #1: non-zero profile.startTime aligns calibrated absolute markers accurately', () => {
  const profile = makeSyntheticProfile({ startTime: 9_500_000, endTime: 9_600_000, samples: [1, 1], timeDeltas: [40000, 60000] })
  const anchor = 123_000_000
  const payload = {
    timestamp_mode: 'absolute',
    timestamp_unit: 'us',
    calibration: { profile_start_us: 9_500_000, monotonic_at_start_us: anchor },
    ranges: [
      { name: 'init', start_us: anchor, end_us: anchor + 40000 },
      { name: 'sql', start_us: anchor + 40000, end_us: anchor + 100000 },
    ],
  }
  const res = analyzeStageAlignedProfile(profile, payload)
  assert.equal(res.calibrated, true)
  assert.equal(res.stages.init.total_us, 40000)
  assert.equal(res.stages.sql.total_us, 60000)
  assert.equal(res.unattributed_us, 0)
})

test('P1 #2: delayed StageTracker creation requires calibration in absolute mode', () => {
  const profile = makeSyntheticProfile({ startTime: 500_000, endTime: 600_000 })
  const tracker = new StageTracker({ timestampMode: 'absolute' })
  tracker.start('late')
  tracker.end('late')
  assert.throws(() => analyzeStageAlignedProfile(profile, tracker.toPayload()), /Missing clock alignment/)
})

test('P1 #3: 2 second offset between profiler start and StageTracker is calibrated accurately', () => {
  const profile = makeSyntheticProfile({ startTime: 10_000_000, endTime: 13_000_000, samples: [1, 1], timeDeltas: [2_000_000, 1_000_000] })
  const anchor = 50_000_000
  const payload = {
    timestamp_mode: 'absolute',
    timestamp_unit: 'us',
    calibration: { profile_start_us: 10_000_000, monotonic_at_start_us: anchor },
    ranges: [{ name: 'after_2s', start_us: anchor + 2_000_000, end_us: anchor + 3_000_000 }],
  }
  const res = analyzeStageAlignedProfile(profile, payload)
  assert.equal(res.unattributed_us, 2_000_000)
  assert.equal(res.stages.after_2s.total_us, 1_000_000)
})

test('P1 #4: microseconds vs milliseconds unit conversion and invalid unit rejection', () => {
  const profile = makeSyntheticProfile({ startTime: 0, endTime: 100_000, samples: [1, 1], timeDeltas: [50_000, 50_000] })
  const res = analyzeStageAlignedProfile(profile, {
    timestamp_mode: 'relative',
    timestamp_unit: 'ms',
    ranges: [
      { name: 'a', start: 0, end: 50 },
      { name: 'b', start: 50, end: 100 },
    ],
  })
  assert.equal(res.stages.a.total_us, 50_000)
  assert.equal(res.stages.b.total_us, 50_000)
  assert.throws(
    () => analyzeStageAlignedProfile(profile, { timestamp_mode: 'relative', timestamp_unit: 'ns', ranges: [{ name: 'x', start: 0, end: 10 }] }),
    /Invalid timestamp unit/,
  )
})

test('P1 #5: overlapping stage ranges are rejected by default', () => {
  const profile = makeSyntheticProfile()
  assert.throws(
    () =>
      analyzeStageAlignedProfile(profile, [
        { name: 'a', start_us: 0, end_us: 60000 },
        { name: 'b', start_us: 40000, end_us: 100000 },
      ]),
    /Overlapping stage ranges/,
  )
})

test('P1 #6: missing or empty stage ranges are rejected', () => {
  const profile = makeSyntheticProfile()
  assert.throws(() => analyzeStageAlignedProfile(profile, []), /missing or empty/)
  assert.throws(() => analyzeStageAlignedProfile(profile, null), /missing or empty/)
})

test('P1 #7: adjacent stages (prev.end_us === cur.start_us) are allowed without overlap error', () => {
  const profile = makeSyntheticProfile({ samples: [1, 1], timeDeltas: [30000, 70000] })
  const res = analyzeStageAlignedProfile(profile, [
    { name: 's1', start_us: 0, end_us: 30000 },
    { name: 's2', start_us: 30000, end_us: 100000 },
  ])
  assert.equal(res.stages.s1.total_us, 30000)
  assert.equal(res.stages.s2.total_us, 70000)
})

test('P1 #8: samples crossing stage boundaries are split proportionally without double-counting', () => {
  const profile = makeSyntheticProfile({ samples: [1], timeDeltas: [100000] })
  const res = analyzeStageAlignedProfile(profile, [
    { name: 'left', start_us: 0, end_us: 25000 },
    { name: 'right', start_us: 25000, end_us: 100000 },
  ])
  assert.equal(res.boundary_rule, STAGE_BOUNDARY_RULE)
  assert.equal(res.boundary_split_samples, 1)
  assert.equal(res.stages.left.total_us, 25000)
  assert.equal(res.stages.right.total_us, 75000)
  assert.equal(res.stages.left.total_us + res.stages.right.total_us + res.unattributed_us, 100000)
})

test('P1 #9: incomplete CPU profile is rejected', () => {
  assert.throws(() => validateCpuProfile({ nodes: [], samples: [], timeDeltas: [], startTime: 0, endTime: 10 }), /Incomplete CPU profile/)
  assert.throws(() => validateCpuProfile({ nodes: [{ id: 1 }], samples: [1, 1], timeDeltas: [10], startTime: 0, endTime: 10 }), /samples\.length/)
  assert.throws(() => validateCpuProfile({ nodes: [{ id: 1 }], samples: [1], timeDeltas: [10], startTime: 100, endTime: 50 }), /invalid endTime/)
})

test('P1 #10: multiple independent workers isolate identity and reject cross-worker mismatch', () => {
  const profile = makeSyntheticProfile()
  const w1 = new StageTracker({ workerId: 'worker-1' })
  w1.start('work')
  w1.end('work')
  const w2 = new StageTracker({ workerId: 'worker-2' })
  w2.start('work')
  w2.end('work')
  assert.equal(w1.toPayload().worker_id, 'worker-1')
  assert.equal(w2.toPayload().worker_id, 'worker-2')
  assert.throws(() => analyzeStageAlignedProfile(profile, w1.toPayload(), { expectedWorkerId: 'worker-2' }), /Worker identity mismatch/)
})

test('P1 integration: real V8 CPU profile via node:inspector aligns calibrated stages', async () => {
  const session = new inspector.Session()
  session.connect()
  const post = (method, params = {}) =>
    new Promise((resolve, reject) => session.post(method, params, (err, res) => (err ? reject(err) : resolve(res))))
  try {
    await post('Profiler.enable')
    await post('Profiler.setSamplingInterval', { interval: 200 })
    const anchorBefore = monotonicNowUs()
    await post('Profiler.start')
    const tracker = new StageTracker({ timestampMode: 'absolute', workerId: 'inspector-main' })
    tracker.start('ddl_load')
    let acc = 0
    for (let i = 0; i < 350000; i++) acc = (acc + Math.imul(i, 2654435761)) | 0
    tracker.start('sql_exec')
    for (let i = 0; i < 350000; i++) acc = (acc ^ Math.imul(i, 2246822519)) | 0
    tracker.end('sql_exec')
    assert.ok(typeof acc === 'number')
    const { profile } = await post('Profiler.stop')
    tracker.calibrate({ profileStartTimeUs: profile.startTime, monotonicAtStartUs: anchorBefore })
    const res = analyzeStageAlignedProfile(profile, tracker.toPayload(), { expectedWorkerId: 'inspector-main' })
    assert.equal(res.calibrated, true)
    assert.ok(res.profile_meta.sample_count > 0)
    assert.ok(res.stages.ddl_load.total_us + res.stages.sql_exec.total_us > 0)
  } finally {
    session.disconnect()
  }
})

test('Reverse symbol mapping: bare minified identifier, duplicates, anonymous, and scriptId mismatch return unknown', () => {
  const mockMap = {
    by_url_js_name: {},
    by_js_name: { $aZ: { wasm_func_index: 7, wasm_name: 'hot_fn' } },
    script_id_to_url: { '42': 'chunk_000.mjs' },
    candidates_by_url_js_name: {
      'chunk_000.mjs::$dup': [
        { wasm_func_index: 1, wasm_name: 'fn_a', generated_line: 10, generated_column: 0 },
        { wasm_func_index: 2, wasm_name: 'fn_b', generated_line: 50, generated_column: 0 },
      ],
    },
    anonymous_by_url: {
      'chunk_000.mjs': [
        { wasm_func_index: 9, wasm_name: 'anon_9', generated_line: 88, generated_column: 4 },
      ],
    },
  }
  // Bare minified identifier MUST return unknown
  const bare = resolveSymbol(mockMap, { functionName: '$aZ' })
  assert.equal(bare.status, 'unknown')
  assert.equal(bare.reason, 'insufficient_qualifiers')

  // Duplicate name without line/col MUST return unknown (ambiguous)
  const dupAmb = resolveSymbol(mockMap, { functionName: '$dup', chunkUrl: 'chunk_000.mjs' })
  assert.equal(dupAmb.status, 'unknown')
  assert.equal(dupAmb.ambiguous, true)

  // Duplicate name WITH line/col resolves uniquely
  const dupOk = resolveSymbol(mockMap, { functionName: '$dup', chunkUrl: 'chunk_000.mjs', generatedLine: 50, generatedColumn: 0 })
  assert.equal(dupOk.status, 'resolved')
  assert.equal(dupOk.wasm_func_index, 2)

  // Anonymous without location returns unknown; with location resolves
  const anonNoLoc = resolveSymbol(mockMap, { functionName: '', chunkUrl: 'chunk_000.mjs' })
  assert.equal(anonNoLoc.status, 'unknown')
  const anonOk = resolveSymbol(mockMap, { functionName: '', chunkUrl: 'chunk_000.mjs', generatedLine: 88, generatedColumn: 4 })
  assert.equal(anonOk.wasm_func_index, 9)

  // scriptId + chunkUrl mismatch returns unknown
  const mismatch = resolveSymbol(mockMap, { functionName: '$dup', scriptId: '42', chunkUrl: 'chunk_999.mjs' })
  assert.equal(mismatch.status, 'unknown')
  assert.equal(mismatch.reason, 'script_id_url_mismatch')
})
