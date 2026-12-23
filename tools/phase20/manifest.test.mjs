import test from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, rmSync, unlinkSync, writeFileSync } from 'node:fs'
import { hostname, tmpdir } from 'node:os'
import { join } from 'node:path'
import { aggregateProfile, sha256File, sha256Hex } from './lib.mjs'
import {
  acquireBenchLock,
  buildFuncReverseMap,
  collectSystemTelemetry,
  hashDirectoryTree,
  LOCK_FILENAME,
  lookupGeneratedFunc,
  stageManifestPath,
  validateStageReuse,
  writeStageManifest,
} from './manifest.mjs'

function makeFixtureEnv() {
  const dir = mkdtempSync(join(tmpdir(), 'unwasm-p21-manifest-'))
  const generatedDir = join(dir, 'generated')
  const buildDir = join(generatedDir, '_build', 'js', 'release', 'build')
  const splitDir = join(dir, 'split')
  mkdirSync(join(generatedDir, 'boot'), { recursive: true })
  mkdirSync(join(generatedDir, 'chunk_000'), { recursive: true })
  mkdirSync(join(buildDir, 'rt'), { recursive: true })
  mkdirSync(splitDir, { recursive: true })

  writeFileSync(join(generatedDir, 'moon.mod'), '{"name":"audit/duckdb"}\n')
  writeFileSync(join(generatedDir, 'w2m_meta.json'), '{"sigLengths":[1]}\n')
  writeFileSync(join(generatedDir, 'boot', 'module.mbt'), 'pub fn init() -> Unit { () }\n')
  writeFileSync(join(generatedDir, 'boot', 'register.mbt'), 'pub fn register() -> Unit { () }\n')
  writeFileSync(
    join(generatedDir, 'chunk_000', 'funcs.mbt'),
    '// wasm func #42: duckdb_exec\n///|\npub fn f_42(rt : @rt.Runtime) -> Int { 42 }\n',
  )
  writeFileSync(join(buildDir, 'rt', 'rt.core'), 'core-bytes')
  writeFileSync(join(splitDir, 'chunk_000.mjs'), 'export function f_42() { return 42 }\n')
  writeFileSync(join(splitDir, 'index.mjs'), "import { f_42 } from './chunk_000.mjs'\nexport { f_42 }\n")

  const transpileStderr = join(dir, 'transpile.stderr')
  writeFileSync(transpileStderr, '        1.50 real         1.20 user         0.10 sys\n')

  const baseExpected = {
    source: { git_commit: 'e855ab473a3cd561ad233c8418c0b91e7f36fbd1', dirty: false, dirty_fingerprint_sha256: null },
    input: {
      fixture_name: 'duckdb-base',
      fixture_version: '1.33.1-dev128.0',
      wasm_sha256: 'a'.repeat(64),
      wasm_bytes: 1024,
    },
    compiler: {
      binary_path: '_build/native/release/build/cmd/main/main.exe',
      binary_sha256: 'b'.repeat(64),
      moon_version: 'moon 0.1.20261207',
      moonc_version: 'moonc v1.0.0',
      target: 'js',
      build_profile: 'release',
    },
    config: {
      ssa_simplify: 'default',
      demand_i64: false,
      build_flags: ['--target', 'native', '--release'],
      split_flags: [],
      minify: true,
      bundle: false,
      lazy: false,
    },
  }

  const genTree = hashDirectoryTree(generatedDir, {
    requiredFiles: ['moon.mod', 'w2m_meta.json', 'boot/module.mbt', 'boot/register.mbt'],
  })
  const trManifest = writeStageManifest(dir, 'transpile', {
    status: 'complete',
    completed_at_utc: '2026-12-24T00:00:00.000Z',
    ...baseExpected,
    dependencies: { upstream_manifest_sha256: null },
    artifacts: { root: 'generated', ...genTree },
    timing: {
      status: 'fresh',
      wall_ms: 1500,
      user_ms: 1200,
      sys_ms: 100,
      max_rss_bytes: 1024 * 1024,
      source_log_sha256: sha256File(transpileStderr),
    },
  })

  const buildTree = hashDirectoryTree(buildDir, { excludeDirs: [], requiredFiles: ['rt/rt.core'] })
  const mbManifest = writeStageManifest(dir, 'moon-build', {
    status: 'complete',
    completed_at_utc: '2026-12-24T00:01:00.000Z',
    ...baseExpected,
    dependencies: { upstream_manifest_sha256: trManifest.sha256 },
    artifacts: { root: 'generated/_build/js/release/build', ...buildTree },
  })

  const splitTree = hashDirectoryTree(splitDir, { excludeDirs: [], requiredFiles: ['index.mjs', 'chunk_000.mjs'] })
  const spManifest = writeStageManifest(dir, 'split-esm', {
    status: 'complete',
    completed_at_utc: '2026-12-24T00:02:00.000Z',
    ...baseExpected,
    dependencies: { upstream_manifest_sha256: mbManifest.sha256 },
    artifacts: { root: 'split', ...splitTree },
  })

  return {
    dir,
    generatedDir,
    buildDir,
    splitDir,
    transpileStderr,
    baseExpected,
    trManifest,
    mbManifest,
    spManifest,
    cleanup: () => rmSync(dir, { recursive: true, force: true }),
  }
}

test('1. fixture change invalidates reuse', () => {
  const env = makeFixtureEnv()
  try {
    const ok = validateStageReuse(
      env.dir,
      'transpile',
      { ...env.baseExpected, dependencies: { upstream_manifest_sha256: null } },
      { stageDir: env.generatedDir, stderrPath: env.transpileStderr },
    )
    assert.equal(ok.ok, true)
    assert.equal(ok.timing.status, 'reused')

    const changed = {
      ...env.baseExpected,
      input: { ...env.baseExpected.input, wasm_sha256: 'c'.repeat(64) },
      dependencies: { upstream_manifest_sha256: null },
    }
    const res = validateStageReuse(env.dir, 'transpile', changed, { stageDir: env.generatedDir })
    assert.equal(res.ok, false)
    assert.match(res.reason, /wasm_sha256/)
  } finally {
    env.cleanup()
  }
})

test('2. compiler binary change invalidates reuse', () => {
  const env = makeFixtureEnv()
  try {
    const changed = {
      ...env.baseExpected,
      compiler: { ...env.baseExpected.compiler, binary_sha256: 'f'.repeat(64) },
      dependencies: { upstream_manifest_sha256: null },
    }
    const res = validateStageReuse(env.dir, 'transpile', changed, { stageDir: env.generatedDir })
    assert.equal(res.ok, false)
    assert.match(res.reason, /binary_sha256/)
  } finally {
    env.cleanup()
  }
})

test('3. demand-i64 toggle invalidates reuse', () => {
  const env = makeFixtureEnv()
  try {
    const changed = {
      ...env.baseExpected,
      config: { ...env.baseExpected.config, ssa_simplify: 'all,demand-i64', demand_i64: true },
      dependencies: { upstream_manifest_sha256: null },
    }
    const res = validateStageReuse(env.dir, 'transpile', changed, { stageDir: env.generatedDir })
    assert.equal(res.ok, false)
    assert.match(res.reason, /ssa_simplify|demand_i64/)
  } finally {
    env.cleanup()
  }
})

test('4. target change invalidates reuse', () => {
  const env = makeFixtureEnv()
  try {
    const changed = {
      ...env.baseExpected,
      compiler: { ...env.baseExpected.compiler, target: 'wasm' },
      dependencies: { upstream_manifest_sha256: env.trManifest.sha256 },
    }
    const res = validateStageReuse(env.dir, 'moon-build', changed, { stageDir: env.buildDir, excludeDirs: [] })
    assert.equal(res.ok, false)
    assert.match(res.reason, /target/)
  } finally {
    env.cleanup()
  }
})

test('5. artifact corruption (1-byte flip, same size) invalidates reuse', () => {
  const env = makeFixtureEnv()
  try {
    // Same byte length as 'export function f_42() { return 42 }\n', 1 char flipped
    writeFileSync(join(env.splitDir, 'chunk_000.mjs'), 'export function f_42() { return 43 }\n')
    const res = validateStageReuse(
      env.dir,
      'split-esm',
      { ...env.baseExpected, dependencies: { upstream_manifest_sha256: env.mbManifest.sha256 } },
      { stageDir: env.splitDir, excludeDirs: [] },
    )
    assert.equal(res.ok, false)
    assert.match(res.reason, /corrupt|hash/)
  } finally {
    env.cleanup()
  }
})

test('6. index.mjs-only (missing chunk_*.mjs) invalidates split reuse', () => {
  const env = makeFixtureEnv()
  try {
    unlinkSync(join(env.splitDir, 'chunk_000.mjs'))
    const res = validateStageReuse(
      env.dir,
      'split-esm',
      { ...env.baseExpected, dependencies: { upstream_manifest_sha256: env.mbManifest.sha256 } },
      { stageDir: env.splitDir, excludeDirs: [] },
    )
    assert.equal(res.ok, false)
    assert.match(res.reason, /missing.*chunk_000\.mjs/)
  } finally {
    env.cleanup()
  }
})

test('7. missing manifest invalidates reuse even when output files exist', () => {
  const env = makeFixtureEnv()
  try {
    unlinkSync(stageManifestPath(env.dir, 'transpile'))
    const res = validateStageReuse(
      env.dir,
      'transpile',
      { ...env.baseExpected, dependencies: { upstream_manifest_sha256: null } },
      { stageDir: env.generatedDir },
    )
    assert.equal(res.ok, false)
    assert.match(res.reason, /missing manifest/)
  } finally {
    env.cleanup()
  }
})

test('8. partial build (missing required file or status=in_progress) invalidates reuse', () => {
  const env = makeFixtureEnv()
  try {
    // Subcase A: missing boot/register.mbt
    unlinkSync(join(env.generatedDir, 'boot', 'register.mbt'))
    const resA = validateStageReuse(
      env.dir,
      'transpile',
      { ...env.baseExpected, dependencies: { upstream_manifest_sha256: null } },
      { stageDir: env.generatedDir },
    )
    assert.equal(resA.ok, false)
    assert.match(resA.reason, /missing required artifact/)

    // Subcase B: manifest status is in_progress
    writeStageManifest(env.dir, 'transpile', {
      status: 'in_progress',
      ...env.baseExpected,
      dependencies: { upstream_manifest_sha256: null },
      artifacts: { root: 'generated', required_files: { 'moon.mod': sha256Hex('x') } },
    })
    const resB = validateStageReuse(
      env.dir,
      'transpile',
      { ...env.baseExpected, dependencies: { upstream_manifest_sha256: null } },
      { stageDir: env.generatedDir },
    )
    assert.equal(resB.ok, false)
    assert.match(resB.reason, /incomplete stage build/)
  } finally {
    env.cleanup()
  }
})

test('9. stale timing (overwritten or missing stderr log) is never reused as fresh numbers', () => {
  const env = makeFixtureEnv()
  try {
    writeFileSync(env.transpileStderr, '        99.99 real         99.00 user         0.99 sys\n')
    const res = validateStageReuse(
      env.dir,
      'transpile',
      { ...env.baseExpected, dependencies: { upstream_manifest_sha256: null } },
      { stageDir: env.generatedDir, stderrPath: env.transpileStderr },
    )
    assert.equal(res.ok, true)
    assert.equal(res.timing.status, 'missing_or_stale')
    assert.equal(res.timing.wall_ms, null)
  } finally {
    env.cleanup()
  }
})

test('10. concurrent invocation is blocked by live lock and recovers stale dead-PID lock', () => {
  const dir = mkdtempSync(join(tmpdir(), 'unwasm-p21-lock-'))
  try {
    const first = acquireBenchLock(dir, { owner: 'runner-1' })
    assert.equal(first.recoveredStale, null)
    assert.throws(
      () => acquireBenchLock(dir, { owner: 'runner-2' }),
      /concurrent benchmark invocation blocked.*runner-1/,
    )
    first.release()

    // Simulate a crashed process by spawning a short-lived child and recording its exited PID
    const dead = spawnSync(process.execPath, ['-e', 'process.exit(0)'])
    assert.ok(dead.pid > 0)
    writeFileSync(
      join(dir, LOCK_FILENAME),
      JSON.stringify({
        owner: 'crashed-runner',
        pid: dead.pid,
        started_at_utc: '2026-12-23T00:00:00.000Z',
        hostname: hostname(),
        work_dir: dir,
      }),
    )
    const recovered = acquireBenchLock(dir, { owner: 'runner-3' })
    assert.equal(recovered.recoveredStale?.pid, dead.pid)
    assert.equal(recovered.recoveredStale?.owner, 'crashed-runner')
    recovered.release()
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('buildFuncReverseMap and aggregateProfile resolve generated symbols to Wasm func indices', () => {
  const env = makeFixtureEnv()
  try {
    const funcMap = buildFuncReverseMap(env.generatedDir)
    assert.equal(funcMap['chunk_000::f_42'].wasm_func_index, 42)
    assert.equal(funcMap['chunk_000::f_42'].wasm_name, 'duckdb_exec')

    const profile = {
      nodes: [
        { id: 1, callFrame: { functionName: '_M0FP12audit6duckdb10chunk__000f__42', url: 'chunk_000.mjs' } },
        { id: 2, callFrame: { functionName: 'f_42', url: 'file:///tmp/split/chunk_000.mjs' } },
      ],
      samples: [1, 2],
      timeDeltas: [300, 100],
    }
    const agg = aggregateProfile(profile, {
      resolveWasmFunc: (frame) => lookupGeneratedFunc(funcMap, frame),
    })
    assert.equal(agg.functions[0].wasm_func_index, 42)
    assert.equal(agg.functions[0].wasm_name, 'duckdb_exec')
    assert.equal(agg.functions[1].wasm_func_index, 42)
  } finally {
    env.cleanup()
  }
})

test('collectSystemTelemetry returns finite host resource readings', () => {
  const tel = collectSystemTelemetry(tmpdir())
  assert.ok(tel.cpu_count >= 1)
  assert.ok(tel.total_mem_bytes > 0)
  assert.ok(tel.available_ram_bytes > 0)
  assert.equal(tel.loadavg.length, 3)
})
