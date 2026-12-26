// Phase 26 Benchmark Integrity & SQL Oracle negative test suite (P1-01 & P1-02).
// Node 18+ compatible (avoids import.meta.dirname).
import test from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  mkdtempSync,
  mkdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  STAGE_STATUS,
  acquireBenchLock,
  buildExpectedStageIdentity,
  hashDirectoryTree,
  recordCompletedStageManifest,
  runStageBuildAtomic,
  validateStageChain,
  verifyJsSyntax,
  verifyStageArtifactReuse,
  verifyWasmFixtureFile,
  writeStageManifest,
} from './artifact_validation.mjs'
import {
  DEFAULT_FLOAT_TOLERANCE,
  compareEncodedValues,
  encodeValue,
  validateOraclePayload,
  verifyAllIterationsAgainstOracle,
  verifyOracleSelfConsistency,
  verifyQueryAgainstOracle,
  validateRunConfig,
  verifyCrossRunConsistency,
  verifyRunAgainstOracle,
} from '../phase25/duckdb_sql_worker.mjs'

const __dirname = dirname(fileURLToPath(import.meta.url))
const WORKER_SCRIPT = resolve(__dirname, '../phase25/duckdb_sql_worker.mjs')

function sha256(buf) {
  return createHash('sha256').update(buf).digest('hex')
}

function makeTempDir(prefix = 'unwasm-p26-') {
  return mkdtempSync(join(tmpdir(), prefix))
}

function minimalValidWasm(extraCustomByte = 0x00) {
  // \0asm version 1 + 1 custom section (id=0, size=3, name="a", 1 payload byte)
  return Buffer.from([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    0x00, 0x03, 0x01, 0x61, extraCustomByte,
  ])
}

function setupStageFixtures(baseDir) {
  const workDir = join(baseDir, 'work')
  const genDir = join(workDir, 'generated')
  const splitDir = join(workDir, 'split')
  const wasmPath = join(baseDir, 'fixture.wasm')
  const wasmBuf = minimalValidWasm(0x42)
  mkdirSync(join(genDir, 'boot'), { recursive: true })
  mkdirSync(splitDir, { recursive: true })
  writeFileSync(wasmPath, wasmBuf)

  // D1 (transpile) artifacts
  writeFileSync(join(genDir, 'moon.mod'), JSON.stringify({ name: 'audit/duckdb' }) + '\n')
  writeFileSync(join(genDir, 'w2m_meta.json'), JSON.stringify({ module: 'duckdb-base', version: 1 }) + '\n')
  writeFileSync(join(genDir, 'boot', 'module.mbt'), 'pub fn init() -> Unit { () }\n')
  writeFileSync(join(genDir, 'boot', 'register.mbt'), 'pub fn register() -> Unit { () }\n')

  // D2 (split-esm) artifacts
  writeFileSync(join(splitDir, 'chunk_0.mjs'), 'export function f0() { return 42 }\n')
  writeFileSync(join(splitDir, 'index.mjs'), "import { f0 } from './chunk_0.mjs'\nexport const run = () => f0()\n")

  const runtimeDeps = {
    'tools/duckdb_legacy_eh/emscripten-core.mjs': sha256(Buffer.from('core-v1')),
    'tools/duckdb_legacy_eh/emscripten-host.mjs': sha256(Buffer.from('host-v1')),
  }

  const baseSource = {
    git_commit: 'a'.repeat(40),
    dirty: false,
    dirty_fingerprint_sha256: null,
    reusable: true,
    reason: null,
  }
  const baseInput = {
    fixture_name: 'duckdb-base',
    fixture_version: '1.33.1-dev128.0',
    wasm_sha256: sha256(wasmBuf),
    wasm_bytes: wasmBuf.length,
  }
  const baseCompiler = {
    binary_path: '/bin/unwasm',
    binary_sha256: 'b'.repeat(64),
    moon_version: 'moon 0.1.2026',
    moonc_version: 'moonc 0.1.2026',
    target: 'js',
    build_profile: 'release',
  }
  const baseConfig = {
    ssa_simplify: 'default',
    demand_i64: false,
    build_flags: [],
    split_flags: [],
    minify: false,
    bundle: false,
    lazy: false,
  }

  const d1Identity = buildExpectedStageIdentity({
    source: baseSource,
    input: baseInput,
    compiler: baseCompiler,
    config: baseConfig,
    runtimeDeps,
    upstreamManifestSha256: null,
  })
  const d1Written = recordCompletedStageManifest({
    workDir,
    stage: 'transpile',
    stageDir: genDir,
    identity: d1Identity,
    durationMs: 1234.5,
  })

  const d2Identity = buildExpectedStageIdentity({
    source: baseSource,
    input: baseInput,
    compiler: baseCompiler,
    config: baseConfig,
    runtimeDeps,
    upstreamManifestSha256: d1Written.sha256,
  })
  const d2Written = recordCompletedStageManifest({
    workDir,
    stage: 'split-esm',
    stageDir: splitDir,
    identity: d2Identity,
    durationMs: 567.8,
  })

  return {
    workDir,
    genDir,
    splitDir,
    wasmPath,
    wasmBuf,
    runtimeDeps,
    baseSource,
    baseInput,
    baseCompiler,
    baseConfig,
    d1Identity,
    d1Written,
    d2Identity,
    d2Written,
  }
}

function makeTable(fields, rows) {
  return { fields, row_count: rows.length, rows }
}

function makeSampleOracle() {
  return {
    status: 'PASS',
    failures: [],
    queries: [
      {
        id: 'q_int',
        approx: false,
        status: 'pass',
        table: makeTable(
          [{ name: 'answer', type: 'Int32', nullable: false }],
          [{ answer: 42 }],
        ),
      },
      {
        id: 'q_float',
        approx: true,
        status: 'pass',
        table: makeTable(
          [{ name: 'revenue', type: 'Float64', nullable: true }],
          [{ revenue: 100.5 }],
        ),
      },
    ],
  }
}

// =============================================================================
// P1-01 Positive baseline
// =============================================================================

test('P1-01 baseline: verified stage chain returns REUSED_VERIFIED with fresh_duration_ms=null and historical_duration_ms preserved', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    const chain = validateStageChain({
      workDir: f.workDir,
      wasmPath: f.wasmPath,
      expectedWasmSha256: f.baseInput.wasm_sha256,
      expectedWasmBytes: f.baseInput.wasm_bytes,
      generatedDir: f.genDir,
      splitDir: f.splitDir,
      expectedIdentity: f.d1Identity,
      requireRuntimeDeps: true,
    })
    assert.equal(chain.D0.status, STAGE_STATUS.PASS)
    assert.equal(chain.D1.status, STAGE_STATUS.REUSED_VERIFIED)
    assert.equal(chain.D1.reused, true)
    assert.equal(chain.D1.fresh_duration_ms, null)
    assert.equal(chain.D1.historical_duration_ms, 1234.5)
    assert.equal(chain.D1.duration_ms, null)

    assert.equal(chain.D2.status, STAGE_STATUS.REUSED_VERIFIED)
    assert.equal(chain.D2.reused, true)
    assert.equal(chain.D2.fresh_duration_ms, null)
    assert.equal(chain.D2.historical_duration_ms, 567.8)
    assert.equal(chain.D2.duration_ms, null)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

// =============================================================================
// P1-01 Negative tests (all 15 cases)
// =============================================================================

test('P1-01 #1: rejects garbage Wasm', () => {
  const tmp = makeTempDir()
  try {
    const badWasm = join(tmp, 'garbage.wasm')
    writeFileSync(badWasm, Buffer.from('not a wasm binary at all!'))
    const res = verifyWasmFixtureFile(badWasm)
    assert.equal(res.milestone.status, STAGE_STATUS.FAIL)
    assert.equal(res.milestone.reached, false)
    assert.match(res.milestone.reason, /invalid_wasm_magic/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #2: rejects unrelated MoonBit module', () => {
  const tmp = makeTempDir()
  try {
    const workDir = join(tmp, 'work')
    const unrelated = join(workDir, 'generated')
    mkdirSync(unrelated, { recursive: true })
    // Has moon.mod.json like an unrelated package, no manifest, no boot/ or w2m_meta.json
    writeFileSync(join(unrelated, 'moon.mod.json'), JSON.stringify({ name: 'someone/else' }))
    writeFileSync(join(unrelated, 'main.mbt'), 'fn main { println("hi") }\n')

    const res = verifyStageArtifactReuse({
      workDir,
      stage: 'transpile',
      stageDir: unrelated,
      expectedIdentity: null,
    })
    assert.equal(res.ok, false)
    assert.equal(res.milestone.status, STAGE_STATUS.UNVERIFIED)
    assert.equal(res.milestone.reached, false)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #3: rejects empty JS', () => {
  const tmp = makeTempDir()
  try {
    const emptyJs = join(tmp, 'index.mjs')
    writeFileSync(emptyJs, '')
    const res = verifyJsSyntax(emptyJs)
    assert.equal(res.ok, false)
    assert.match(res.reason, /empty_js_file/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #4: rejects corrupted JS', () => {
  const tmp = makeTempDir()
  try {
    const badJs = join(tmp, 'index.mjs')
    writeFileSync(badJs, 'export function broken( { return 42 }\n')
    const res = verifyJsSyntax(badJs)
    assert.equal(res.ok, false)
    assert.match(res.reason, /broken_js_syntax/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #5: rejects stale manifest (old schema)', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    const mPath = join(f.workDir, 'manifests', 'transpile.manifest.json')
    const data = JSON.parse(readFileSync(mPath, 'utf8'))
    data.schema = 'unwasm-old-manifest-v1'
    writeFileSync(mPath, JSON.stringify(data, null, 2))
    const res = verifyStageArtifactReuse({
      workDir: f.workDir,
      stage: 'transpile',
      stageDir: f.genDir,
      expectedIdentity: f.d1Identity,
    })
    assert.equal(res.ok, false)
    assert.equal(res.milestone.status, STAGE_STATUS.FAIL)
    assert.match(res.milestone.reason, /schema mismatch/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #6: rejects different compiler commit', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    const otherIdentity = {
      ...f.d1Identity,
      source: { ...f.baseSource, git_commit: 'c'.repeat(40) },
    }
    const res = verifyStageArtifactReuse({
      workDir: f.workDir,
      stage: 'transpile',
      stageDir: f.genDir,
      expectedIdentity: otherIdentity,
    })
    assert.equal(res.ok, false)
    assert.match(res.milestone.reason, /source\.git_commit/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #7: rejects dirty source change', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    const dirtyIdentity = {
      ...f.d1Identity,
      source: {
        git_commit: f.baseSource.git_commit,
        dirty: true,
        dirty_fingerprint_sha256: 'd'.repeat(64),
        reusable: true,
        reason: null,
      },
    }
    const res = verifyStageArtifactReuse({
      workDir: f.workDir,
      stage: 'transpile',
      stageDir: f.genDir,
      expectedIdentity: dirtyIdentity,
    })
    assert.equal(res.ok, false)
    assert.match(res.milestone.reason, /source\.dirty/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #8: rejects modified optimization flags', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    const modifiedOpt = {
      ...f.d1Identity,
      config: { ...f.baseConfig, ssa_simplify: 'aggressive', minify: true },
    }
    const res = verifyStageArtifactReuse({
      workDir: f.workDir,
      stage: 'transpile',
      stageDir: f.genDir,
      expectedIdentity: modifiedOpt,
    })
    assert.equal(res.ok, false)
    assert.match(res.milestone.reason, /config\.ssa_simplify/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #9: rejects different runtime version (dependency hash mismatch)', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    const newRuntimeIdentity = {
      ...f.d2Identity,
      runtime_deps: {
        ...f.runtimeDeps,
        'tools/duckdb_legacy_eh/emscripten-core.mjs': sha256(Buffer.from('core-v2')),
      },
    }
    const res = verifyStageArtifactReuse({
      workDir: f.workDir,
      stage: 'split-esm',
      stageDir: f.splitDir,
      expectedIdentity: newRuntimeIdentity,
      requireRuntimeDeps: true,
    })
    assert.equal(res.ok, false)
    assert.match(res.milestone.reason, /runtime_dep_mismatch/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #10: rejects incompatible fixture (different SHA-256)', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    const otherWasm = join(tmp, 'other.wasm')
    const otherBuf = minimalValidWasm(0x99)
    writeFileSync(otherWasm, otherBuf)
    const res = verifyWasmFixtureFile(otherWasm, {
      expectedSha256: f.baseInput.wasm_sha256,
      expectedBytes: f.baseInput.wasm_bytes,
    })
    assert.equal(res.milestone.status, STAGE_STATUS.FAIL)
    assert.match(res.milestone.reason, /wasm_sha256_mismatch/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #11: rejects interrupted publication (status=in_progress)', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    const artifacts = hashDirectoryTree(f.genDir, { stage: 'transpile' })
    writeStageManifest(f.workDir, 'transpile', {
      status: 'in_progress',
      source: f.baseSource,
      input: f.baseInput,
      compiler: f.baseCompiler,
      config: f.baseConfig,
      dependencies: { upstream_manifest_sha256: null },
      artifacts: { root: f.genDir, ...artifacts },
    })
    const res = verifyStageArtifactReuse({
      workDir: f.workDir,
      stage: 'transpile',
      stageDir: f.genDir,
      expectedIdentity: f.d1Identity,
    })
    assert.equal(res.ok, false)
    assert.match(res.milestone.reason, /incomplete stage build/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #12: blocks concurrent build via benchmark exclusion lock', () => {
  const tmp = makeTempDir()
  try {
    const lock1 = acquireBenchLock(tmp, { owner: 'worker-1' })
    try {
      assert.throws(() => acquireBenchLock(tmp, { owner: 'worker-2' }), /concurrent benchmark invocation blocked/)
    } finally {
      lock1.release()
    }
    const lock2 = acquireBenchLock(tmp, { owner: 'worker-2' })
    lock2.release()
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #13: rejects mixed-generation artifacts (D1 regenerated, stale D2)', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    // Regenerate D1 with a slightly different generated file -> new D1 manifest hash
    writeFileSync(join(f.genDir, 'boot', 'module.mbt'), 'pub fn init() -> Unit { let _ = 1 }\n')
    const newD1 = recordCompletedStageManifest({
      workDir: f.workDir,
      stage: 'transpile',
      stageDir: f.genDir,
      identity: f.d1Identity,
      durationMs: 1300,
    })
    assert.notEqual(newD1.sha256, f.d1Written.sha256)

    // D2 still points at old D1 manifest sha256 -> chain validation MUST reject D2
    const chain = validateStageChain({
      workDir: f.workDir,
      wasmPath: f.wasmPath,
      expectedWasmSha256: f.baseInput.wasm_sha256,
      generatedDir: f.genDir,
      splitDir: f.splitDir,
      expectedIdentity: f.d1Identity,
      requireRuntimeDeps: true,
    })
    assert.equal(chain.D1.status, STAGE_STATUS.REUSED_VERIFIED)
    assert.equal(chain.D2.status, STAGE_STATUS.FAIL)
    assert.equal(chain.D2.reached, false)
    assert.match(chain.D2.reason, /upstream_manifest_sha256/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #14: rejects missing dependency (missing runtime deps or missing chunk)', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    // Missing chunk referenced by index.mjs
    rmSync(join(f.splitDir, 'chunk_0.mjs'))
    const res1 = verifyStageArtifactReuse({
      workDir: f.workDir,
      stage: 'split-esm',
      stageDir: f.splitDir,
      expectedIdentity: f.d2Identity,
      requireRuntimeDeps: true,
    })
    assert.equal(res1.ok, false)
    assert.match(res1.milestone.reason, /missing referenced chunk/)

    // Restore chunk, remove runtime_deps from manifest when required
    writeFileSync(join(f.splitDir, 'chunk_0.mjs'), 'export function f0() { return 42 }\n')
    const mPath = join(f.workDir, 'manifests', 'split-esm.manifest.json')
    const m = JSON.parse(readFileSync(mPath, 'utf8'))
    delete m.runtime_deps
    writeFileSync(mPath, JSON.stringify(m, null, 2))
    const res2 = verifyStageArtifactReuse({
      workDir: f.workDir,
      stage: 'split-esm',
      stageDir: f.splitDir,
      expectedIdentity: f.d2Identity,
      requireRuntimeDeps: true,
    })
    assert.equal(res2.ok, false)
    assert.match(res2.milestone.reason, /missing_manifest_runtime_deps/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

test('P1-01 #15: rejects hash mismatch (1-byte flip, same size)', () => {
  const tmp = makeTempDir()
  try {
    const f = setupStageFixtures(tmp)
    const chunkPath = join(f.splitDir, 'chunk_0.mjs')
    // Flip '42' -> '43' (identical file size)
    writeFileSync(chunkPath, 'export function f0() { return 43 }\n')
    const res = verifyStageArtifactReuse({
      workDir: f.workDir,
      stage: 'split-esm',
      stageDir: f.splitDir,
      expectedIdentity: f.d2Identity,
      requireRuntimeDeps: true,
    })
    assert.equal(res.ok, false)
    assert.match(res.milestone.reason, /hash mismatch/)
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
})

// =============================================================================
// P1-02 SQL Oracle completeness & negative tests (all 12 cases + extras)
// =============================================================================

test('P1-02 #1: rejects empty oracle', () => {
  const res = validateOraclePayload({ status: 'PASS', queries: [] })
  assert.equal(res.ok, false)
  assert.match(res.reasons.join(';'), /oracle_queries_empty/)
})

test('P1-02 #2: rejects missing query in oracle or actual', () => {
  const oracle = makeSampleOracle()
  const missingInOracle = validateOraclePayload(oracle, { expectedQueryIds: ['q_int', 'q_float', 'q_missing'] })
  assert.equal(missingInOracle.ok, false)
  assert.match(missingInOracle.reasons.join(';'), /oracle_missing_expected_query: q_missing/)

  const missingInActual = verifyRunAgainstOracle(
    [{ id: 'q_int', approx: false, tables: [oracle.queries[0].table] }],
    oracle,
    { expectedQueryIds: ['q_int', 'q_float'] },
  )
  assert.equal(missingInActual.ok, false)
  assert.match(missingInActual.reasons.join(';'), /actual_missing_expected_query: q_float/)
})

test('P1-02 #3: rejects duplicate query in oracle or actual', () => {
  const oracle = makeSampleOracle()
  const dupOracle = { ...oracle, queries: [oracle.queries[0], oracle.queries[0]] }
  const resOracle = validateOraclePayload(dupOracle)
  assert.equal(resOracle.ok, false)
  assert.match(resOracle.reasons.join(';'), /oracle_duplicate_query_id: q_int/)

  const resActual = verifyRunAgainstOracle(
    [
      { id: 'q_int', approx: false, tables: [oracle.queries[0].table] },
      { id: 'q_int', approx: false, tables: [oracle.queries[0].table] },
      { id: 'q_float', approx: true, tables: [oracle.queries[1].table] },
    ],
    oracle,
  )
  assert.equal(resActual.ok, false)
  assert.match(resActual.reasons.join(';'), /actual_duplicate_query_id: q_int/)
})

test('P1-02 #4: rejects unexpected extra query', () => {
  const oracle = makeSampleOracle()
  const res = verifyRunAgainstOracle(
    [
      { id: 'q_int', approx: false, tables: [oracle.queries[0].table] },
      { id: 'q_float', approx: true, tables: [oracle.queries[1].table] },
      { id: 'q_extra', approx: false, tables: [oracle.queries[0].table] },
    ],
    oracle,
  )
  assert.equal(res.ok, false)
  assert.match(res.reasons.join(';'), /unexpected_extra_query_id: q_extra/)
})

test('P1-02 #5: rejects intentionally wrong first iteration', () => {
  const expected = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 1 }])
  const wrong = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 999 }])
  const res = verifyAllIterationsAgainstOracle([wrong, expected, expected], expected)
  assert.equal(res.ok, false)
  assert.equal(res.iterations_checked, 3)
  assert.match(res.reasons.join(';'), /iter_0:rows_mismatch/)
})

test('P1-02 #6: rejects intentionally wrong middle iteration', () => {
  const expected = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 1 }])
  const wrong = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 2 }])
  const res = verifyAllIterationsAgainstOracle([expected, wrong, expected], expected)
  assert.equal(res.ok, false)
  assert.equal(res.iterations_checked, 3)
  assert.match(res.reasons.join(';'), /iter_1:rows_mismatch/)
})

test('P1-02 #7: rejects wrong final iteration', () => {
  const expected = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 1 }])
  const wrong = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 3 }])
  const res = verifyAllIterationsAgainstOracle([expected, expected, wrong], expected)
  assert.equal(res.ok, false)
  assert.equal(res.iterations_checked, 3)
  assert.match(res.reasons.join(';'), /iter_2:rows_mismatch/)
})

test('P1-02 #8: rejects wrong column types', () => {
  const oracle = makeTable([{ name: 'x', type: 'Int64', nullable: false }], [{ x: { $bigint: '42' } }])
  const actual = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: { $bigint: '42' } }])
  const res = verifyQueryAgainstOracle(actual, oracle)
  assert.equal(res.ok, false)
  assert.match(res.reasons.join(';'), /column_type_mismatch/)
})

test('P1-02 #9: rejects wrong row counts', () => {
  const oracle = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 1 }, { x: 2 }])
  const actual = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 1 }])
  const res = verifyQueryAgainstOracle(actual, oracle)
  assert.equal(res.ok, false)
  assert.match(res.reasons.join(';'), /row_count_mismatch/)
})

test('P1-02 #10: distinguishes NULL vs zero', () => {
  assert.equal(compareEncodedValues(null, 0), false)
  assert.equal(compareEncodedValues(0, null), false)
  assert.equal(compareEncodedValues(null, null), true)
  const oracle = makeTable([{ name: 'v', type: 'Int32', nullable: true }], [{ v: null }])
  const actual = makeTable([{ name: 'v', type: 'Int32', nullable: true }], [{ v: 0 }])
  const res = verifyQueryAgainstOracle(actual, oracle)
  assert.equal(res.ok, false)
  assert.match(res.reasons.join(';'), /rows_mismatch/)
})

test('P1-02 #11: rejects truncated BIGINT (Number precision loss)', () => {
  const exact = encodeValue(9007199254740993n)
  const truncatedNum = Number(9007199254740993n) // rounds to 9007199254740992
  const truncatedObj = { $bigint: String(truncatedNum) }
  assert.equal(compareEncodedValues(truncatedNum, exact), false)
  assert.equal(compareEncodedValues(truncatedObj, exact), false)
  assert.equal(compareEncodedValues({ $bigint: '9007199254740993' }, exact), true)
})

test('P1-02 #12: rejects failed oracle generation', () => {
  const oracle = makeSampleOracle()
  oracle.status = 'FAIL'
  oracle.failures = [{ id: 'q_int', reasons: ['syntax error'] }]
  const res = validateOraclePayload(oracle)
  assert.equal(res.ok, false)
  assert.match(res.reasons.join(';'), /oracle_generation_failed/)
  assert.match(res.reasons.join(';'), /oracle_has_failures/)
})

test('P1-02 extra: oracle self-consistency catches drift across iterations', () => {
  const t0 = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 10 }])
  const t1 = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 10 }])
  const t2Bad = makeTable([{ name: 'x', type: 'Int32', nullable: false }], [{ x: 11 }])
  assert.equal(verifyOracleSelfConsistency([t0, t1]).ok, true)
  const fail = verifyOracleSelfConsistency([t0, t1, t2Bad])
  assert.equal(fail.ok, false)
  assert.match(fail.reasons.join(';'), /self_consistency_iter_2/)
})

test('P1-02 extra: verifyRunAgainstOracle records explicit float tolerance and passes valid run', () => {
  const oracle = makeSampleOracle()
  const actualQueries = [
    { id: 'q_int', approx: false, tables: [oracle.queries[0].table] },
    {
      id: 'q_float',
      approx: true,
      tables: [
        makeTable([{ name: 'revenue', type: 'Float64', nullable: true }], [{ revenue: 100.5 + 1e-11 }]),
        makeTable([{ name: 'revenue', type: 'Float64', nullable: true }], [{ revenue: 100.5 - 1e-11 }]),
      ],
    },
  ]
  const res = verifyRunAgainstOracle(actualQueries, oracle, {
    relTol: DEFAULT_FLOAT_TOLERANCE.relTol,
    absTol: DEFAULT_FLOAT_TOLERANCE.absTol,
  })
  assert.equal(res.ok, true)
  assert.equal(res.status, 'PASS')
  assert.equal(res.verified_queries, 2)
  assert.deepEqual(res.tolerance, DEFAULT_FLOAT_TOLERANCE)
})

test('P1-02 extra: CLI fails fast when --mode generated omits --oracle-json', () => {
  const res = spawnSync(
    process.execPath,
    [
      WORKER_SCRIPT,
      '--mode', 'generated',
      '--wasm', '/tmp/nonexistent.wasm',
      '--generated', '/tmp/nonexistent-gen',
      '--split', '/tmp/nonexistent-split',
      '--pkg-dir', '/tmp/nonexistent-pkg',
      '--out', '/tmp/nonexistent-out.json',
    ],
    { encoding: 'utf8' },
  )
  assert.notEqual(res.status, 0)
  assert.match(res.stderr, /--oracle-json is MANDATORY/)
})


test('P26 recovery (4): runStageBuildAtomic never publishes failed build over existing artifact', () => {
  const dir = mkdtempSync(join(tmpdir(), 'unwasm-atomic-'))
  try {
    const target = join(dir, 'stage_out')
    mkdirSync(target, { recursive: true })
    writeFileSync(join(target, 'good.mjs'), 'export const v = 1;\n')
    assert.throws(
      () =>
        runStageBuildAtomic({
          targetDir: target,
          buildFn: (staging) => {
            writeFileSync(join(staging, 'good.mjs'), 'export const v = 2;\n')
            throw new Error('simulated build crash')
          },
        }),
      /simulated build crash/,
    )
    assert.equal(readFileSync(join(target, 'good.mjs'), 'utf8'), 'export const v = 1;\n')
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('P26 recovery (4b): runStageBuildAtomic rolls back when manifest recording fails', () => {
  const dir = mkdtempSync(join(tmpdir(), 'unwasm-atomic-rb-'))
  try {
    const target = join(dir, 'stage_out')
    mkdirSync(target, { recursive: true })
    writeFileSync(join(target, 'good.mjs'), 'export const v = 10;\n')
    assert.throws(
      () =>
        runStageBuildAtomic({
          targetDir: target,
          buildFn: (staging) => {
            writeFileSync(join(staging, 'good.mjs'), 'export const v = 20;\n')
          },
          recordManifestFn: () => {
            throw new Error('manifest write failed')
          },
        }),
      /rolled back/,
    )
    assert.equal(readFileSync(join(target, 'good.mjs'), 'utf8'), 'export const v = 10;\n')
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('P26 recovery (6): validateRunConfig rejects 0, negative, NaN, Infinity, non-integer', () => {
  for (const bad of [0, -1, -5, Number.NaN, Number.POSITIVE_INFINITY, 1.5, 'abc']) {
    assert.equal(validateRunConfig({ iters: bad }).ok, false, `iters=${bad} must fail`)
    assert.equal(validateRunConfig({ runs: bad }).ok, false, `runs=${bad} must fail`)
  }
  assert.equal(validateRunConfig({ iters: 3, runs: 2, warmup: 0 }).ok, true)
})

test('P26 recovery (7): verifyRunAgainstOracle and verifyCrossRunConsistency report explicit comparison counts', () => {
  const oracle = makeSampleOracle()
  const actualQueries = [
    { id: 'q_int', approx: false, tables: [oracle.queries[0].table] },
    { id: 'q_float', approx: true, tables: [oracle.queries[1].table] },
  ]
  const single = verifyRunAgainstOracle(actualQueries, oracle, DEFAULT_FLOAT_TOLERANCE)
  assert.equal(single.ok, true)
  assert.equal(single.comparedQueryCount, 2)
  assert.equal(single.passedComparisonCount, 2)
  assert.equal(single.failedComparisonCount, 0)

  const cross = verifyCrossRunConsistency([{ queries: actualQueries }, { queries: actualQueries }], oracle, DEFAULT_FLOAT_TOLERANCE)
  assert.equal(cross.ok, true)
  assert.equal(cross.runsChecked, 2)
  assert.equal(cross.comparedQueryCount, 4)
  assert.equal(cross.passedComparisonCount, 4)

  const emptyCross = verifyCrossRunConsistency([], oracle, DEFAULT_FLOAT_TOLERANCE)
  assert.equal(emptyCross.ok, false)
  assert.equal(emptyCross.comparedQueryCount, 0)
})
