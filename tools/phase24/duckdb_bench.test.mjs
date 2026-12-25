import test from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  MANIFEST_SCHEMA,
  hashDirectoryTree,
  stageManifestPath,
  writeStageManifest,
} from '../phase20/manifest.mjs'
import { STATUS, evaluateDuckDbBench } from './duckdb_bench.mjs'

// Minimal valid WebAssembly binary: \0asm + version 1
const VALID_WASM = Buffer.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00])

function sha256(buf) {
  return createHash('sha256').update(buf).digest('hex')
}

function makeExpectedIdentity(wasmBuf, overrides = {}) {
  const base = {
    source: {
      git_commit: 'a'.repeat(40),
      dirty: false,
      dirty_fingerprint_sha256: null,
      reusable: true,
    },
    input: {
      fixture_name: 'duckdb-test',
      fixture_version: '1.0.0',
      wasm_sha256: sha256(wasmBuf),
      wasm_bytes: wasmBuf.length,
    },
    compiler: {
      binary_path: '/usr/local/bin/unwasm',
      binary_sha256: 'b'.repeat(64),
      moon_version: 'moon 0.1.20261218',
      moonc_version: 'moonc v0.1.20261218',
      target: 'js',
      build_profile: 'release',
    },
    config: {
      ssa_simplify: 'all',
      demand_i64: false,
      build_flags: ['--target', 'js', '--release'],
      split_flags: ['--lazy'],
      minify: false,
      bundle: false,
      lazy: true,
    },
    dependencies: {
      upstream_manifest_sha256: null,
    },
  }
  return {
    ...base,
    ...overrides,
    source: { ...base.source, ...(overrides.source ?? {}) },
    input: { ...base.input, ...(overrides.input ?? {}) },
    compiler: { ...base.compiler, ...(overrides.compiler ?? {}) },
    config: { ...base.config, ...(overrides.config ?? {}) },
    dependencies: { ...base.dependencies, ...(overrides.dependencies ?? {}) },
  }
}

function makeStageManifest(stage, stageDir, identity, overrides = {}) {
  const tree = hashDirectoryTree(stageDir, { stage })
  return {
    schema: MANIFEST_SCHEMA,
    stage,
    status: 'complete',
    completed_at_utc: '2026-12-25T00:00:01.000Z',
    source: identity.source,
    input: identity.input,
    compiler: identity.compiler,
    config: identity.config,
    dependencies: identity.dependencies,
    artifacts: {
      root: stageDir,
      ...tree,
    },
    timing: {
      status: 'fresh',
      wall_ms: 123.4,
      user_ms: 100.0,
      sys_ms: 10.0,
      max_rss_bytes: 1024 * 1024,
      source_log_sha256: null,
    },
    ...overrides,
  }
}

function createValidWorkspace() {
  const root = mkdtempSync(join(tmpdir(), 'phase24-bench-test-'))
  const wasmPath = join(root, 'fixture.wasm')
  writeFileSync(wasmPath, VALID_WASM)

  const genDir = join(root, 'generated')
  mkdirSync(join(genDir, 'boot'), { recursive: true })
  writeFileSync(join(genDir, 'moon.mod'), 'name = "duckdb_gen"\n')
  writeFileSync(join(genDir, 'w2m_meta.json'), '{"functions":1}\n')
  writeFileSync(join(genDir, 'boot/module.mbt'), 'pub fn init() -> Unit { () }\n')
  writeFileSync(join(genDir, 'boot/register.mbt'), 'pub fn register() -> Unit { () }\n')

  const buildDir = join(root, 'build')
  mkdirSync(join(buildDir, 'rt'), { recursive: true })
  writeFileSync(join(buildDir, 'rt/rt.core'), 'core-ir')
  const rawJs = join(buildDir, 'main.js')
  writeFileSync(rawJs, 'export const ok = true;\n')

  const splitDir = join(root, 'split')
  mkdirSync(splitDir, { recursive: true })
  writeFileSync(join(splitDir, 'index.mjs'), 'export function load() { return 42; }\n')

  const identity = makeExpectedIdentity(VALID_WASM)

  const mTranspile = makeStageManifest('transpile', genDir, identity)
  const transpileHash = writeStageManifest(root, 'transpile', mTranspile).sha256

  const buildIdentity = makeExpectedIdentity(VALID_WASM, {
    dependencies: { upstream_manifest_sha256: transpileHash },
  })
  const mBuild = makeStageManifest('moon-build', buildDir, buildIdentity)
  const buildHash = writeStageManifest(root, 'moon-build', mBuild).sha256

  const splitIdentity = makeExpectedIdentity(VALID_WASM, {
    dependencies: { upstream_manifest_sha256: buildHash },
  })
  const mSplit = makeStageManifest('split-esm', splitDir, splitIdentity)
  writeStageManifest(root, 'split-esm', mSplit)

  return { root, wasmPath, genDir, buildDir, splitDir, rawJs, identity }
}

test('negative: invalid Wasm (truncated section) fails D0 and blocks D1-D8', () => {
  const root = mkdtempSync(join(tmpdir(), 'phase24-neg-'))
  try {
    const wasmPath = join(root, 'bad.wasm')
    // Valid header + section id 1 + length 10, but 0 payload bytes
    writeFileSync(wasmPath, Buffer.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x01, 0x0a]))
    const report = evaluateDuckDbBench({ wasm: wasmPath, generatedDir: root, workDir: root })
    assert.equal(report.milestones.D0.status, STATUS.FAIL)
    assert.equal(report.milestones.D0.reached, false)
    assert.match(report.milestones.D0.reason, /truncated_wasm_section/)
    assert.equal(report.milestones.D1.status, STATUS.BLOCKED)
    assert.equal(report.milestones.D3.status, STATUS.BLOCKED)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('negative: empty Wasm fails D0', () => {
  const root = mkdtempSync(join(tmpdir(), 'phase24-neg-'))
  try {
    const wasmPath = join(root, 'empty.wasm')
    writeFileSync(wasmPath, Buffer.alloc(0))
    const report = evaluateDuckDbBench({ wasm: wasmPath, workDir: root })
    assert.equal(report.milestones.D0.status, STATUS.FAIL)
    assert.equal(report.milestones.D0.reason, 'empty_wasm_file')
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('negative: random text as Wasm fails D0', () => {
  const root = mkdtempSync(join(tmpdir(), 'phase24-neg-'))
  try {
    const wasmPath = join(root, 'random.wasm')
    writeFileSync(wasmPath, 'hello world not a wasm binary!')
    const report = evaluateDuckDbBench({ wasm: wasmPath, workDir: root })
    assert.equal(report.milestones.D0.status, STATUS.FAIL)
    assert.equal(report.milestones.D0.reason, 'invalid_wasm_magic')
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('negative: broken JS syntax fails D2', () => {
  const ws = createValidWorkspace()
  try {
    writeFileSync(ws.rawJs, 'export const broken = (;\n')
    // Re-sign moon-build manifest so hash passes, proving JS syntax check catches it
    const mBuild = makeStageManifest('moon-build', ws.buildDir, makeExpectedIdentity(VALID_WASM, {
      dependencies: {
        upstream_manifest_sha256: writeStageManifest(
          ws.root,
          'transpile',
          makeStageManifest('transpile', ws.genDir, ws.identity),
        ).sha256,
      },
    }))
    writeStageManifest(ws.root, 'moon-build', mBuild)

    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      buildDir: ws.buildDir,
      rawJs: ws.rawJs,
      manifestDir: ws.root,
      expectedIdentity: ws.identity,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D0.status, STATUS.PASS)
    assert.equal(report.milestones.D1.status, STATUS.PASS)
    assert.equal(report.milestones.D2.status, STATUS.FAIL)
    assert.match(report.milestones.D2.reason, /broken_js_syntax/)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('negative: unrelated .mbt without manifest is UNVERIFIED (never PASS)', () => {
  const root = mkdtempSync(join(tmpdir(), 'phase24-neg-'))
  try {
    const wasmPath = join(root, 'fixture.wasm')
    writeFileSync(wasmPath, VALID_WASM)
    const genDir = join(root, 'gen')
    mkdirSync(genDir, { recursive: true })
    writeFileSync(join(genDir, 'unrelated.mbt'), 'fn foo() -> Int { 1 }\n')

    const report = evaluateDuckDbBench({
      wasm: wasmPath,
      generatedDir: genDir,
      manifestDir: root,
      expectedIdentity: makeExpectedIdentity(VALID_WASM),
      workDir: root,
    })
    assert.equal(report.milestones.D0.status, STATUS.PASS)
    assert.equal(report.milestones.D1.status, STATUS.UNVERIFIED)
    assert.equal(report.milestones.D1.reached, false)
    assert.match(report.milestones.D1.reason, /missing_manifest/)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('negative: missing manifest with valid files is UNVERIFIED', () => {
  const ws = createValidWorkspace()
  try {
    rmSync(stageManifestPath(ws.root, 'transpile'))
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      buildDir: ws.buildDir,
      manifestDir: ws.root,
      expectedIdentity: ws.identity,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D1.status, STATUS.UNVERIFIED)
    assert.equal(report.milestones.D2.status, STATUS.BLOCKED)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('negative: stale manifest (different wasm_sha256) fails D1', () => {
  const ws = createValidWorkspace()
  try {
    const otherWasm = Buffer.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00])
    writeFileSync(ws.wasmPath, otherWasm)
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      manifestDir: ws.root,
      expectedIdentity: makeExpectedIdentity(otherWasm),
      workDir: ws.root,
    })
    assert.equal(report.milestones.D0.status, STATUS.PASS)
    assert.equal(report.milestones.D1.status, STATUS.FAIL)
    assert.match(report.milestones.D1.reason, /input\.wasm_sha256/)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('negative: wrong compiler SHA fails D1', () => {
  const ws = createValidWorkspace()
  try {
    const wrongCompiler = makeExpectedIdentity(VALID_WASM, {
      source: { git_commit: 'c'.repeat(40) },
    })
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      manifestDir: ws.root,
      expectedIdentity: wrongCompiler,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D1.status, STATUS.FAIL)
    assert.match(report.milestones.D1.reason, /source\.git_commit/)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('negative: different optimization flags fails D1', () => {
  const ws = createValidWorkspace()
  try {
    const diffFlags = makeExpectedIdentity(VALID_WASM, {
      config: { ssa_simplify: 'all,sroa' },
    })
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      manifestDir: ws.root,
      expectedIdentity: diffFlags,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D1.status, STATUS.FAIL)
    assert.match(report.milestones.D1.reason, /config\.ssa_simplify/)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('negative: partial build (incomplete status marker) fails D1', () => {
  const ws = createValidWorkspace()
  try {
    const partial = makeStageManifest('transpile', ws.genDir, ws.identity, { status: 'in_progress' })
    writeStageManifest(ws.root, 'transpile', partial)
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      manifestDir: ws.root,
      expectedIdentity: ws.identity,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D1.status, STATUS.FAIL)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('negative: corrupted artifact (modified after manifest) fails D1', () => {
  const ws = createValidWorkspace()
  try {
    writeFileSync(join(ws.genDir, 'boot/module.mbt'), '// tampered!\n')
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      manifestDir: ws.root,
      expectedIdentity: ws.identity,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D1.status, STATUS.FAIL)
    assert.match(report.milestones.D1.reason, /tree_sha256|hash|mismatch/i)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('negative: incompatible target fails D1', () => {
  const ws = createValidWorkspace()
  try {
    const nativeTarget = makeExpectedIdentity(VALID_WASM, {
      compiler: { target: 'native' },
    })
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      manifestDir: ws.root,
      expectedIdentity: nativeTarget,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D1.status, STATUS.FAIL)
    assert.match(report.milestones.D1.reason, /compiler\.target/)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('negative: incomplete dependency chain (D2 upstream hash mismatch) fails D2', () => {
  const ws = createValidWorkspace()
  try {
    const badDep = makeExpectedIdentity(VALID_WASM, {
      dependencies: { upstream_manifest_sha256: 'f'.repeat(64) },
    })
    const mBuild = makeStageManifest('moon-build', ws.buildDir, badDep)
    writeStageManifest(ws.root, 'moon-build', mBuild)

    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      buildDir: ws.buildDir,
      manifestDir: ws.root,
      expectedIdentity: ws.identity,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D1.status, STATUS.PASS)
    assert.equal(report.milestones.D2.status, STATUS.FAIL)
    assert.match(report.milestones.D2.reason, /upstream_manifest_sha256/)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('negative: empty directory fails D1', () => {
  const ws = createValidWorkspace()
  try {
    const emptyDir = join(ws.root, 'empty_dir')
    mkdirSync(emptyDir, { recursive: true })
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: emptyDir,
      manifestDir: ws.root,
      expectedIdentity: ws.identity,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D1.status, STATUS.FAIL)
    assert.match(report.milestones.D1.reason, /empty_directory/)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('positive + P1-02: valid D0-D2 without SQL execution marks D3-D8 NOT_RUN', () => {
  const ws = createValidWorkspace()
  try {
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      buildDir: ws.buildDir,
      splitDir: ws.splitDir,
      rawJs: ws.rawJs,
      manifestDir: ws.root,
      expectedIdentity: ws.identity,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D0.status, STATUS.PASS)
    assert.equal(report.milestones.D1.status, STATUS.PASS)
    assert.equal(report.milestones.D2.status, STATUS.PASS)
    for (const id of ['D3', 'D4', 'D5', 'D6', 'D7', 'D8']) {
      assert.equal(report.milestones[id].status, STATUS.NOT_RUN)
      assert.equal(report.milestones[id].reached, false)
    }
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('positive + P1-02: valid D0-D2 with real SQL workload result marks D3-D8 PASS', () => {
  const ws = createValidWorkspace()
  try {
    const sqlResult = {
      schema: 'unwasm-phase20-duckdb-sql-v1',
      wasm_sha256: sha256(VALID_WASM),
      status: 'PASS',
      timings: {
        module_require_ms: 12.5,
        engine_load_ms: 45.0,
        runtime_init_ms: 120.0,
        connect_ms: 8.0,
        setup: { total_ms: 210.0 },
        teardown_ms: 3.2,
      },
      queries: [{ id: 'q1', status: 'pass', samples_ms: [15.4] }],
      failures: [],
    }
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      buildDir: ws.buildDir,
      splitDir: ws.splitDir,
      rawJs: ws.rawJs,
      manifestDir: ws.root,
      expectedIdentity: ws.identity,
      sqlResult,
      workDir: ws.root,
    })
    for (const id of ['D0', 'D1', 'D2', 'D3', 'D4', 'D5', 'D6', 'D7', 'D8']) {
      assert.equal(report.milestones[id].status, STATUS.PASS, `expected ${id} PASS`)
      assert.equal(report.milestones[id].reached, true)
    }
    assert.equal(report.startup_breakdown_ms.module_require_ms, 12.5)
    assert.equal(report.startup_breakdown_ms.engine_load_ms, 45.0)
    assert.equal(report.startup_breakdown_ms.runtime_init_ms, 120.0)
    assert.equal(report.startup_breakdown_ms.connect_ms, 8.0)
    assert.equal(report.startup_breakdown_ms.first_query_ms, 15.4)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})

test('negative + P1-02: SQL workload query mismatch fails D7', () => {
  const ws = createValidWorkspace()
  try {
    const sqlResult = {
      schema: 'unwasm-phase20-duckdb-sql-v1',
      wasm_sha256: sha256(VALID_WASM),
      status: 'FAIL',
      timings: {
        module_require_ms: 10,
        engine_load_ms: 20,
        runtime_init_ms: 30,
        connect_ms: 5,
        setup: { total_ms: 50 },
        teardown_ms: 2,
      },
      queries: [{ id: 'q1', status: 'mismatch', samples_ms: [9.1] }],
      failures: [{ id: 'q1', reason: 'result mismatch' }],
    }
    const report = evaluateDuckDbBench({
      wasm: ws.wasmPath,
      generatedDir: ws.genDir,
      buildDir: ws.buildDir,
      splitDir: ws.splitDir,
      rawJs: ws.rawJs,
      manifestDir: ws.root,
      expectedIdentity: ws.identity,
      sqlResult,
      workDir: ws.root,
    })
    assert.equal(report.milestones.D6.status, STATUS.PASS)
    assert.equal(report.milestones.D7.status, STATUS.FAIL)
    assert.match(report.milestones.D7.reason, /sql_query_failures: 1/)
    assert.equal(report.milestones.D8.status, STATUS.PASS)
  } finally {
    rmSync(ws.root, { recursive: true, force: true })
  }
})
