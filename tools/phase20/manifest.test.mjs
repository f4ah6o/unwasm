import test from 'node:test'
import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, unlinkSync, writeFileSync } from 'node:fs'
import { hostname, tmpdir } from 'node:os'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { aggregateProfile, sha256File, sha256Hex } from './lib.mjs'
import {
  acquireBenchLock,
  buildFuncReverseMap,
  collectSourceIdentity,
  collectSystemTelemetry,
  hashDirectoryTree,
  LOCK_FILENAME,
  lookupGeneratedFunc,
  MANIFEST_SCHEMA,
  STAGE_CONTRACTS,
  stageManifestPath,
  validateManifestStructure,
  validateStageReuse,
  walkStageFiles,
  writeStageManifest,
} from './manifest.mjs'

function makeFixtureEnv() {
  const dir = mkdtempSync(join(tmpdir(), 'unwasm-p22-manifest-'))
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
  writeFileSync(join(buildDir, 'rt', 'rt.js'), 'export const rt = 1;\n')
  writeFileSync(join(buildDir, 'rt', 'rt.wasm'), Buffer.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00]))
  writeFileSync(join(buildDir, 'rt', 'rt.mi'), 'moonbit-interface-cache-v1')
  writeFileSync(join(splitDir, 'chunk_000.mjs'), 'export function f_42() { return 42 }\n')
  writeFileSync(join(splitDir, 'index.mjs'), "import { f_42 } from './chunk_000.mjs'\nexport { f_42 }\n")

  const transpileStderr = join(dir, 'transpile.stderr')
  writeFileSync(transpileStderr, '        1.50 real         1.20 user         0.10 sys\n')

  const baseExpected = {
    source: {
      git_commit: '683f96f84483ce4a4cd1987d11a7e965731e4c2c',
      dirty: false,
      dirty_fingerprint_sha256: null,
      reusable: true,
      reason: null,
    },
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

  const genTree = hashDirectoryTree(generatedDir, { stage: 'transpile' })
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

  const buildTree = hashDirectoryTree(buildDir, { stage: 'moon-build' })
  const mbManifest = writeStageManifest(dir, 'moon-build', {
    status: 'complete',
    completed_at_utc: '2026-12-24T00:01:00.000Z',
    ...baseExpected,
    dependencies: { upstream_manifest_sha256: trManifest.sha256 },
    artifacts: { root: 'generated/_build/js/release/build', ...buildTree },
  })

  const splitTree = hashDirectoryTree(splitDir, { stage: 'split-esm', requiredFiles: ['chunk_000.mjs'] })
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
    const res = validateStageReuse(env.dir, 'moon-build', changed, { stageDir: env.buildDir })
    assert.equal(res.ok, false)
    assert.match(res.reason, /target/)
  } finally {
    env.cleanup()
  }
})

test('5. artifact corruption (1-byte flip, same size) invalidates reuse', () => {
  const env = makeFixtureEnv()
  try {
    writeFileSync(join(env.splitDir, 'chunk_000.mjs'), 'export function f_42() { return 43 }\n')
    const res = validateStageReuse(
      env.dir,
      'split-esm',
      { ...env.baseExpected, dependencies: { upstream_manifest_sha256: env.mbManifest.sha256 } },
      { stageDir: env.splitDir },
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
      { stageDir: env.splitDir },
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
    unlinkSync(join(env.generatedDir, 'boot', 'register.mbt'))
    const resA = validateStageReuse(
      env.dir,
      'transpile',
      { ...env.baseExpected, dependencies: { upstream_manifest_sha256: null } },
      { stageDir: env.generatedDir },
    )
    assert.equal(resA.ok, false)
    assert.match(resA.reason, /missing required artifact/)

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
  const dir = mkdtempSync(join(tmpdir(), 'unwasm-p22-lock-'))
  try {
    const lock1 = acquireBenchLock(dir, { owner: 'test-1' })
    assert.equal(lock1.recoveredStale, null)
    assert.ok(lock1.token)
    assert.throws(() => acquireBenchLock(dir, { owner: 'test-2' }), /concurrent benchmark invocation blocked/)
    lock1.release()

    const dead = spawnSync(process.execPath, ['-e', 'process.exit(0)'])
    assert.ok(dead.pid > 0)
    writeFileSync(
      join(dir, LOCK_FILENAME),
      JSON.stringify({
        owner: 'crashed-run',
        pid: dead.pid,
        started_at_utc: '2026-12-23T00:00:00.000Z',
        hostname: hostname(),
        token: 'dead-token-1',
      }),
    )
    const lock2 = acquireBenchLock(dir, { owner: 'recovery-run' })
    assert.equal(lock2.recoveredStale?.pid, dead.pid)
    assert.equal(lock2.recoveredStale?.owner, 'crashed-run')
    lock2.release()
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('11. buildFuncReverseMap and aggregateProfile resolve generated symbols to Wasm func indices', () => {
  const env = makeFixtureEnv()
  try {
    const funcMap = buildFuncReverseMap(env.generatedDir)
    assert.equal(funcMap['chunk_000::f_42']?.wasm_func_index, 42)
    assert.equal(funcMap['chunk_000::f_42']?.wasm_name, 'duckdb_exec')

    const profile = {
      nodes: [
        { id: 1, callFrame: { functionName: '_M0FP12audit6duckdb10chunk__000f__42', url: 'file:///split/chunk_000.mjs' } },
        { id: 2, callFrame: { functionName: 'getFloat32', url: '' } },
      ],
      samples: [1, 1, 2],
      timeDeltas: [100, 200, 50],
    }
    const agg = aggregateProfile(profile, {
      resolveWasmFunc: (frame) => lookupGeneratedFunc(funcMap, frame),
    })
    assert.equal(agg.functions[0].wasm_func_index, 42)
    assert.equal(agg.functions[0].wasm_name, 'duckdb_exec')
    assert.equal(agg.functions[0].chunk, 'chunk_000')
  } finally {
    env.cleanup()
  }
})

test('12. collectSystemTelemetry returns finite host resource readings', () => {
  const tel = collectSystemTelemetry(process.cwd())
  assert.ok(tel.cpu_count >= 1)
  assert.ok(tel.total_mem_bytes > 0)
  assert.ok(tel.available_ram_bytes >= 0)
  assert.equal(tel.loadavg.length, 3)
})

// =========================================================================
// Phase 22 — R22-03: Unified Stage Hash Contract
// =========================================================================

test('R22-03: moon-build reuse succeeds unchanged and ignores excluded .mi/.d/.map/.log files', () => {
  const env = makeFixtureEnv()
  try {
    const exp = { ...env.baseExpected, dependencies: { upstream_manifest_sha256: env.trManifest.sha256 } }
    assert.equal(validateStageReuse(env.dir, 'moon-build', exp, { stageDir: env.buildDir }).ok, true)

    // Mutate .mi and add .d / .map / .log excluded metadata files
    writeFileSync(join(env.buildDir, 'rt', 'rt.mi'), 'modified-mi-contents-12345')
    writeFileSync(join(env.buildDir, 'rt', 'rt.d'), 'dep-file')
    writeFileSync(join(env.buildDir, 'rt', 'rt.js.map'), '{"version":3}')
    writeFileSync(join(env.buildDir, 'rt', 'build.log'), 'debug log')
    assert.equal(validateStageReuse(env.dir, 'moon-build', exp, { stageDir: env.buildDir }).ok, true)

    // Generation and validation target file sets match identically
    const genFiles = walkStageFiles(env.buildDir, { stage: 'moon-build' })
    const valFiles = walkStageFiles(env.buildDir, { stage: 'moon-build' })
    assert.deepEqual(genFiles, valFiles)
    assert.ok(genFiles.every((f) => f.endsWith('.core') || f.endsWith('.js') || f.endsWith('.wasm')))
  } finally {
    env.cleanup()
  }
})

test('R22-03: moon-build rejects .core, .js, .wasm modifications and add/delete/rename', () => {
  for (const [label, mutate] of [
    ['.core modified', (d) => writeFileSync(join(d, 'rt', 'rt.core'), 'core-bytes-tampered')],
    ['.js modified', (d) => writeFileSync(join(d, 'rt', 'rt.js'), 'export const rt = 2;\n')],
    ['.wasm modified', (d) => writeFileSync(join(d, 'rt', 'rt.wasm'), Buffer.from([0x00, 0x61, 0x73, 0x6d, 0x02, 0x00, 0x00, 0x00]))],
    ['target file added', (d) => writeFileSync(join(d, 'rt', 'extra.js'), 'export const x = 1;\n')],
    ['target file deleted', (d) => unlinkSync(join(d, 'rt', 'rt.js'))],
    ['target file renamed', (d) => renameSync(join(d, 'rt', 'rt.js'), join(d, 'rt', 'rt_renamed.js'))],
  ]) {
    const env = makeFixtureEnv()
    try {
      mutate(env.buildDir)
      const exp = { ...env.baseExpected, dependencies: { upstream_manifest_sha256: env.trManifest.sha256 } }
      const res = validateStageReuse(env.dir, 'moon-build', exp, { stageDir: env.buildDir })
      assert.equal(res.ok, false, `expected rejection for ${label}`)
    } finally {
      env.cleanup()
    }
  }
})

test('R22-03: incompatible v1 manifest schema is explicitly rejected', () => {
  const env = makeFixtureEnv()
  try {
    const mPath = stageManifestPath(env.dir, 'transpile')
    const raw = JSON.parse(readFileSync(mPath, 'utf8'))
    raw.schema = 'unwasm-phase21-stage-manifest-v1'
    writeFileSync(mPath, JSON.stringify(raw, null, 2) + '\n')
    const res = validateStageReuse(
      env.dir,
      'transpile',
      { ...env.baseExpected, dependencies: { upstream_manifest_sha256: null } },
      { stageDir: env.generatedDir },
    )
    assert.equal(res.ok, false)
    assert.match(res.reason, /schema mismatch/)
  } finally {
    env.cleanup()
  }
})

// =========================================================================
// Phase 22 — R22-04: Incomplete Manifest Rejection
// =========================================================================

test('R22-04: rejects missing tree_sha256, partial required_files, and missing/wrong-type fields', () => {
  const env = makeFixtureEnv()
  try {
    const mPath = stageManifestPath(env.dir, 'transpile')
    const valid = JSON.parse(readFileSync(mPath, 'utf8'))

    const mutations = [
      ['missing tree_sha256', (m) => { delete m.artifacts.tree_sha256 }],
      ['partial required_files missing boot/register.mbt', (m) => { delete m.artifacts.required_files['boot/register.mbt'] }],
      ['unsafe path in required_files', (m) => { m.artifacts.required_files['../escape'] = 'a'.repeat(64) }],
      ['missing source', (m) => { delete m.source }],
      ['invalid input.wasm_bytes type', (m) => { m.input.wasm_bytes = '1024' }],
      ['invalid compiler.binary_sha256', (m) => { m.compiler.binary_sha256 = 'not-a-sha' }],
      ['invalid config.demand_i64 type', (m) => { m.config.demand_i64 = 'false' }],
      ['invalid dependencies for transpile', (m) => { m.dependencies.upstream_manifest_sha256 = 'a'.repeat(64) }],
      ['missing artifacts.file_count', (m) => { delete m.artifacts.file_count }],
    ]

    for (const [label, mutate] of mutations) {
      const copy = structuredClone(valid)
      mutate(copy)
      writeFileSync(mPath, JSON.stringify(copy, null, 2) + '\n')
      const res = validateStageReuse(
        env.dir,
        'transpile',
        { ...env.baseExpected, dependencies: { upstream_manifest_sha256: null } },
        { stageDir: env.generatedDir },
      )
      assert.equal(res.ok, false, `expected rejection for: ${label}`)
      assert.equal(validateManifestStructure(copy, 'transpile').ok, false, `structure check should reject: ${label}`)
    }
  } finally {
    env.cleanup()
  }
})

test('R22-04: hashDirectoryTree fails fast on missing required file and writeStageManifest rejects incomplete complete-manifest', () => {
  const env = makeFixtureEnv()
  try {
    unlinkSync(join(env.generatedDir, 'boot', 'register.mbt'))
    assert.throws(
      () => hashDirectoryTree(env.generatedDir, { stage: 'transpile' }),
      /missing required artifact 'boot\/register\.mbt'/,
    )
    assert.throws(
      () =>
        writeStageManifest(env.dir, 'transpile', {
          status: 'complete',
          ...env.baseExpected,
          dependencies: { upstream_manifest_sha256: null },
          artifacts: { root: 'generated', file_count: 1, total_bytes: 10, required_files: { 'moon.mod': 'a'.repeat(64) } },
        }),
      /refusing to write incomplete/,
    )
  } finally {
    env.cleanup()
  }
})

// =========================================================================
// Phase 22 — R22-05: Deterministic collectSourceIdentity
// =========================================================================

function git(cwd, args) {
  const r = spawnSync('git', args, { cwd, encoding: 'utf8' })
  assert.equal(r.status, 0, `git ${args.join(' ')} failed: ${r.stderr}`)
  return r.stdout
}

test('R22-05: collectSourceIdentity handles clean, unstaged, staged, untracked, binary, unicode/spaces, excludePaths, and git failure', () => {
  const repo = mkdtempSync(join(tmpdir(), 'unwasm-p22-git-'))
  const nonGit = mkdtempSync(join(tmpdir(), 'unwasm-p22-nongit-'))
  try {
    git(repo, ['init'])
    git(repo, ['config', 'user.email', 'test@example.com'])
    git(repo, ['config', 'user.name', 'Test'])
    writeFileSync(join(repo, 'a.txt'), 'hello\n')
    writeFileSync(join(repo, 'bin.dat'), Buffer.from([0, 1, 2, 3, 255]))
    git(repo, ['add', '.'])
    git(repo, ['commit', '-m', 'init'])

    // 1. Clean repo
    const idClean = collectSourceIdentity(repo)
    assert.equal(idClean.reusable, true)
    assert.equal(idClean.dirty, false)
    assert.equal(idClean.dirty_fingerprint_sha256, null)
    assert.match(idClean.git_commit, /^[0-9a-f]{40}$/)

    // 2. Benchmark workDir inside repo excluded via excludePaths does not self-invalidate
    const benchOut = join(repo, 'bench_work')
    mkdirSync(benchOut, { recursive: true })
    writeFileSync(join(benchOut, 'manifest.json'), '{"stage":"transpile"}\n')
    const idExcl = collectSourceIdentity(repo, { excludePaths: [benchOut] })
    assert.equal(idExcl.dirty, false)
    assert.equal(idExcl.reusable, true)
    assert.equal(idExcl.dirty_fingerprint_sha256, null)

    // 3. Untracked file content changes alter fingerprint
    const uPath = join(repo, '日本語 space file.txt')
    writeFileSync(uPath, 'untracked-v1')
    const idUntracked1 = collectSourceIdentity(repo, { excludePaths: [benchOut] })
    assert.equal(idUntracked1.dirty, true)
    assert.equal(idUntracked1.reusable, true)
    assert.match(idUntracked1.dirty_fingerprint_sha256, /^[0-9a-f]{64}$/)

    writeFileSync(uPath, 'untracked-v2')
    const idUntracked2 = collectSourceIdentity(repo, { excludePaths: [benchOut] })
    assert.notEqual(idUntracked1.dirty_fingerprint_sha256, idUntracked2.dirty_fingerprint_sha256)
    unlinkSync(uPath)

    // 4. Staged vs unstaged changes both alter fingerprint
    writeFileSync(join(repo, 'a.txt'), 'staged-v1\n')
    git(repo, ['add', 'a.txt'])
    const idStaged1 = collectSourceIdentity(repo, { excludePaths: [benchOut] })
    writeFileSync(join(repo, 'a.txt'), 'staged-v2\n')
    const idStaged2 = collectSourceIdentity(repo, { excludePaths: [benchOut] })
    assert.notEqual(idStaged1.dirty_fingerprint_sha256, idStaged2.dirty_fingerprint_sha256)

    // 5. Binary change alters fingerprint
    writeFileSync(join(repo, 'bin.dat'), Buffer.from([0, 1, 2, 4, 255]))
    const idBin = collectSourceIdentity(repo, { excludePaths: [benchOut] })
    assert.notEqual(idStaged2.dirty_fingerprint_sha256, idBin.dirty_fingerprint_sha256)

    // 6. Git failure is NEVER misclassified as clean
    const idFail = collectSourceIdentity(nonGit)
    assert.equal(idFail.reusable, false)
    assert.equal(idFail.dirty, true)
    assert.ok(idFail.reason && idFail.reason.length > 0)

    const env = makeFixtureEnv()
    try {
      const res = validateStageReuse(
        env.dir,
        'transpile',
        { ...env.baseExpected, source: idFail, dependencies: { upstream_manifest_sha256: null } },
        { stageDir: env.generatedDir },
      )
      assert.equal(res.ok, false)
      assert.match(res.reason, /not reusable/)
    } finally {
      env.cleanup()
    }
  } finally {
    rmSync(repo, { recursive: true, force: true })
    rmSync(nonGit, { recursive: true, force: true })
  }
})

// =========================================================================
// Phase 22 — R22-06: Race-free acquireBenchLock & Multi-process Concurrency
// =========================================================================

test('R22-06: refuses corrupt lock, remote host lock, and PID-reused live lock with manual instructions', () => {
  const dir = mkdtempSync(join(tmpdir(), 'unwasm-p22-lock-edge-'))
  try {
    const lockPath = join(dir, LOCK_FILENAME)

    // Corrupt lock
    writeFileSync(lockPath, '{not valid json')
    assert.throws(() => acquireBenchLock(dir), /corrupt or unreadable.*rm -f/)

    // Remote host lock
    writeFileSync(
      lockPath,
      JSON.stringify({ owner: 'remote', pid: 999999, hostname: 'other-host.local', started_at_utc: '2026-12-24T00:00:00.000Z', token: 't1' }),
    )
    assert.throws(() => acquireBenchLock(dir), /belongs to another host.*rm -f/)

    // PID reuse / live PID lock
    writeFileSync(
      lockPath,
      JSON.stringify({ owner: 'reused-pid', pid: 424242, hostname: hostname(), started_at_utc: '2026-12-24T00:00:00.000Z', token: 't2' }),
    )
    assert.throws(
      () => acquireBenchLock(dir, { verifyPidAlive: () => true }),
      /concurrent benchmark invocation blocked/,
    )
    unlinkSync(lockPath)

    // Ownership token check on release(): never delete another owner's lock
    const lock = acquireBenchLock(dir, { owner: 'owner-a' })
    writeFileSync(
      lockPath,
      JSON.stringify({ owner: 'owner-b', pid: process.pid, hostname: hostname(), token: 'different-token' }),
    )
    lock.release()
    const stillThere = JSON.parse(readFileSync(lockPath, 'utf8'))
    assert.equal(stillThere.token, 'different-token')
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('R22-06: multi-process concurrency test allows at most 1 owner on stale-lock race', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'unwasm-p22-lock-mp-'))
  const manifestUrl = pathToFileURL(join(process.cwd(), 'tools/phase20/manifest.mjs')).href
  try {
    // Seed a stale lock with a confirmed-dead PID
    const dead = spawnSync(process.execPath, ['-e', 'process.exit(0)'])
    writeFileSync(
      join(dir, LOCK_FILENAME),
      JSON.stringify({
        owner: 'dead-predecessor',
        pid: dead.pid,
        hostname: hostname(),
        started_at_utc: '2026-12-23T00:00:00.000Z',
        token: 'dead-token-mp',
      }),
    )

    const workerCode = `
      import { readFileSync, writeFileSync } from 'node:fs';
      import { join } from 'node:path';
      import { acquireBenchLock } from ${JSON.stringify(manifestUrl)};
      const dir = process.argv[1];
      const workerId = process.argv[2];
      const goFile = join(dir, '.go');
      writeFileSync(join(dir, '.ready-' + workerId), '1');
      while (true) {
        try { readFileSync(goFile); break; } catch {}
      }
      try {
        const lock = acquireBenchLock(dir, { owner: 'worker-' + process.pid });
        const acquiredAt = Date.now();
        // Hold lock briefly and verify our token is still intact on disk
        const holdUntil = acquiredAt + 250;
        while (Date.now() < holdUntil) {}
        const onDisk = JSON.parse(readFileSync(lock.lockPath, 'utf8'));
        const intact = onDisk.token === lock.token && onDisk.pid === process.pid;
        const releasedAt = Date.now();
        lock.release();
        process.stdout.write(JSON.stringify({ won: true, intact, token: lock.token, acquiredAt, releasedAt }) + '\\n');
      } catch (err) {
        process.stdout.write(JSON.stringify({ won: false, error: err.message }) + '\\n');
      }
    `

    const numWorkers = 8
    const workerPromises = Array.from({ length: numWorkers }, (_, idx) =>
        new Promise((resolvePromise, rejectPromise) => {
          const child = spawn(process.execPath, ['--input-type=module', '-e', workerCode, dir, String(idx)], {
            stdio: ['ignore', 'pipe', 'pipe'],
          })
          let out = ''
          let err = ''
          child.stdout.on('data', (d) => { out += d })
          child.stderr.on('data', (d) => { err += d })
          child.on('error', rejectPromise)
          child.on('close', (code) => {
            if (code !== 0) rejectPromise(new Error(`worker exited ${code}: ${err}`))
            else resolvePromise(JSON.parse(out.trim()))
          })
        }),
      )

    // Wait until all workers are booted and ready at the barrier, then release them simultaneously
    const deadline = Date.now() + 5000
    while (Date.now() < deadline) {
      let ready = 0
      for (let i = 0; i < numWorkers; i++) {
        try {
          readFileSync(join(dir, `.ready-${i}`))
          ready++
        } catch {}
      }
      if (ready === numWorkers) break
      await new Promise((r) => setTimeout(r, 15))
    }
    writeFileSync(join(dir, '.go'), 'go')
    const results = await Promise.all(workerPromises)

    const winners = results.filter((r) => r.won)
    assert.ok(winners.length >= 1, 'at least 1 worker must acquire the lock')
    // Verify strict mutual exclusion: no two winners may overlap in [acquiredAt, releasedAt]
    winners.sort((a, b) => a.acquiredAt - b.acquiredAt)
    for (let i = 1; i < winners.length; i++) {
      assert.ok(
        winners[i].acquiredAt >= winners[i - 1].releasedAt,
        `concurrent lock ownership detected: ${JSON.stringify(winners[i - 1])} vs ${JSON.stringify(winners[i])}`,
      )
    }
    assert.equal(winners.length, 1, `expected exactly 1 lock winner during synchronized race, got ${winners.length}`)
    for (const w of winners) {
      assert.equal(w.intact, true, 'winning worker lock token must remain intact during hold')
    }
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})
