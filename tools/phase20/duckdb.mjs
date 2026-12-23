// Phase 20/21 DuckDB-Wasm (base) benchmark runner with manifest integrity,
// stage dependency verification, exclusion lock, and pre/post telemetry.
//
// Usage:
//   node tools/phase20/duckdb.mjs [--work-dir .local/phase20-a/duckdb]
//     [--cache .local/phase20-a/fixtures] [--iters 5] [--warmup 2]
//     [--ssa-simplify default|all,demand-i64] [--demand-i64] [--target js]
//     [--reuse-generated] [--reuse-split] [--strict-reuse]
//     [--skip-split] [--skip-compress] [--profile]
import { spawnSync } from 'node:child_process'
import { createReadStream, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { Writable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import { createBrotliCompress, createGzip, constants as zlibConstants } from 'node:zlib'
import { cpus, loadavg, platform, arch } from 'node:os'
import { join, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'
import { aggregateProfile, parseCliApplied, parseTimeOutput, sha256File } from './lib.mjs'
import { fetchFixture, fixturePath } from './fixtures.mjs'
import {
  acquireBenchLock,
  buildFuncReverseMap,
  collectSourceIdentity,
  collectSystemTelemetry,
  hashDirectoryTree,
  lookupGeneratedFunc,
  validateStageReuse,
  writeStageManifest,
} from './manifest.mjs'

const root = resolve(import.meta.dirname, '../..')
const argv = process.argv.slice(2)
const opts = {
  workDir: '.local/phase20-a/duckdb',
  cache: '.local/phase20-a/fixtures',
  iters: 5,
  warmup: 2,
  ssaSimplify: 'default',
  demandI64: false,
  target: 'js',
  reuseGenerated: false,
  reuseSplit: false,
  strictReuse: false,
  skipSplit: false,
  skipCompress: false,
  profile: false,
}
for (let i = 0; i < argv.length; i++) {
  const a = argv[i]
  if (a === '--work-dir') opts.workDir = argv[++i]
  else if (a === '--cache') opts.cache = argv[++i]
  else if (a === '--iters') opts.iters = Number(argv[++i])
  else if (a === '--warmup') opts.warmup = Number(argv[++i])
  else if (a === '--ssa-simplify') opts.ssaSimplify = argv[++i]
  else if (a === '--demand-i64') opts.demandI64 = true
  else if (a === '--target') opts.target = argv[++i]
  else if (a === '--reuse-generated') opts.reuseGenerated = true
  else if (a === '--reuse-split') opts.reuseSplit = true
  else if (a === '--strict-reuse') opts.strictReuse = true
  else if (a === '--skip-split') opts.skipSplit = true
  else if (a === '--skip-compress') opts.skipCompress = true
  else if (a === '--profile') opts.profile = true
  else throw new Error(`unknown argument: ${a}`)
}
if (opts.demandI64 && opts.ssaSimplify === 'default') {
  opts.ssaSimplify = 'all,demand-i64'
} else if (!opts.demandI64 && /\bdemand-i64\b/.test(opts.ssaSimplify)) {
  opts.demandI64 = true
}

const workDir = resolve(root, opts.workDir)
const cache = resolve(root, opts.cache)
const generatedDir = join(workDir, 'generated')
const splitDir = join(workDir, 'split')
const pkgDir = join(workDir, 'pkg')
const profileDir = join(workDir, 'profiles')
mkdirSync(workDir, { recursive: true })

function run(cmd, args, cwd = root, extra = {}) {
  const t0 = performance.now()
  const res = spawnSync(cmd, args, { cwd, encoding: 'utf8', maxBuffer: 1024 * 1024 * 1024, ...extra })
  return { status: res.status, stdout: res.stdout ?? '', stderr: res.stderr ?? '', ms: performance.now() - t0 }
}

function runTimed(cmd, args, cwd = root) {
  if (existsSync('/usr/bin/time')) {
    const flag = platform() === 'darwin' ? '-l' : '-v'
    return run('/usr/bin/time', [flag, cmd, ...args], cwd)
  }
  return run(cmd, args, cwd)
}

function must(res, label) {
  if (res.status !== 0) {
    process.stderr.write(`[duckdb] ${label} failed (exit ${res.status})\n${res.stdout?.slice(-3000) ?? ''}\n${res.stderr?.slice(-3000) ?? ''}\n`)
    throw new Error(`${label} failed`)
  }
  return res
}

function walkFiles(dir, pred, out = []) {
  if (!existsSync(dir)) return out
  const stack = [dir]
  while (stack.length) {
    const d = stack.pop()
    for (const ent of readdirSync(d, { withFileTypes: true })) {
      const full = join(d, ent.name)
      if (ent.isDirectory()) {
        if (ent.name === '_build' || ent.name === 'node_modules' || ent.name === '.git') continue
        stack.push(full)
      } else if (!pred || pred(full)) out.push(full)
    }
  }
  return out
}

function treeStats(dir) {
  let bytes = 0
  let files = 0
  let mbtBytes = 0
  let mbtFiles = 0
  let largest = { path: null, bytes: 0 }
  for (const full of walkFiles(dir, () => true)) {
    const st = statSync(full)
    bytes += st.size
    files++
    if (st.size > largest.bytes) largest = { path: full.slice(dir.length + 1), bytes: st.size }
    if (full.endsWith('.mbt')) {
      mbtBytes += st.size
      mbtFiles++
    }
  }
  return { bytes, files, mbt_bytes: mbtBytes, mbt_files: mbtFiles, largest_file: largest }
}

async function compressedTotal(files, makeTransform) {
  let total = 0
  for (const f of files) {
    await pipeline(
      createReadStream(f),
      makeTransform(),
      new Writable({
        write(chunk, _enc, cb) {
          total += chunk.length
          cb()
        },
      }),
    )
  }
  return total
}

const lock = acquireBenchLock(workDir, { owner: 'duckdb.mjs' })
const onSignal = (sig) => {
  lock.release()
  process.exit(sig === 'SIGINT' ? 130 : 143)
}
process.on('SIGINT', onSignal)
process.on('SIGTERM', onSignal)

try {
  const telemetryStart = collectSystemTelemetry(workDir)
  const sourceIdentity = collectSourceIdentity(root)
  const moonVersion = run('moon', ['version']).stdout.trim()
  const mooncVersion = run('moonc', ['-v']).stdout.trim() || 'unknown'

  const env = {
    timestamp_utc: new Date().toISOString(),
    node: process.version,
    v8: process.versions.v8,
    moon: moonVersion,
    moonc: mooncVersion,
    source: sourceIdentity,
    platform: platform(),
    arch: arch(),
    cpu_model: cpus()[0]?.model ?? 'unknown',
    loadavg_start: loadavg(),
    telemetry_start: telemetryStart,
    lock_recovered_stale: lock.recoveredStale,
    options: opts,
  }
  const result = {
    schema: 'unwasm-phase21-duckdb-v1',
    env,
    fixture: null,
    transpile: null,
    compile: null,
    split: null,
    sizes: null,
    sql: null,
    profile: null,
  }

  // 1. fixture
  const fx = fetchFixture(cache, 'duckdb-base')
  const wasmPath = fixturePath(cache, 'duckdb-base')
  const fixtureMeta = {
    name: 'duckdb-base',
    package: '@duckdb/duckdb-wasm',
    version: '1.33.1-dev128.0',
    license: 'MIT',
    source: 'https://registry.npmjs.org/@duckdb/duckdb-wasm/-/duckdb-wasm-1.33.1-dev128.0.tgz',
    bytes: fx.bytes,
    sha256: fx.sha256,
  }
  result.fixture = fixtureMeta

  // 2. npm host package (upstream Emscripten glue + Arrow adapter)
  const tgz = join(cache, 'duckdb-wasm-1.33.1-dev128.0.tgz')
  const installedWasm = join(pkgDir, 'node_modules/@duckdb/duckdb-wasm/dist/duckdb-base.wasm')
  let pkgInstall = { status: 'reused' }
  if (!existsSync(installedWasm) || sha256File(installedWasm) !== fx.sha256) {
    mkdirSync(pkgDir, { recursive: true })
    writeFileSync(join(pkgDir, 'package.json'), '{"private":true}\n')
    const npm = must(
      run('npm', [
        'install',
        '--prefix',
        pkgDir,
        '--cache',
        join(pkgDir, 'npm-cache'),
        '--no-fund',
        '--no-audit',
        '--no-save',
        '--ignore-scripts',
        tgz,
        'apache-arrow@17.0.0',
      ]),
      'npm install duckdb host',
    )
    pkgInstall = { status: 'installed', wall_ms: npm.ms }
  }
  result.npm_host = { ...pkgInstall, arrow: 'apache-arrow@17.0.0', node_blocking: 'dist/duckdb-node-blocking.cjs' }

  // 3. transpile (build CLI first so compiler binary hash is always known)
  const cliBuild = must(run('moon', ['build', '--target', 'native', '--release', 'cmd/main']), 'CLI release build')
  const cli = join(root, '_build/native/release/build/cmd/main/main.exe')
  const compilerBinarySha256 = sha256File(cli)

  const commonExpected = {
    source: sourceIdentity,
    input: {
      fixture_name: fixtureMeta.name,
      fixture_version: fixtureMeta.version,
      wasm_sha256: fixtureMeta.sha256,
      wasm_bytes: fixtureMeta.bytes,
    },
    compiler: {
      binary_path: '_build/native/release/build/cmd/main/main.exe',
      binary_sha256: compilerBinarySha256,
      moon_version: moonVersion,
      moonc_version: mooncVersion,
      target: opts.target,
      build_profile: 'release',
    },
    config: {
      ssa_simplify: opts.ssaSimplify,
      demand_i64: opts.demandI64,
      build_flags: ['--target', 'native', '--release'],
      split_flags: [],
      minify: true,
      bundle: false,
      lazy: false,
    },
  }

  let transpileManifestSha = null
  const transpileStderrPath = join(workDir, 'transpile.stderr')
  let reusedTranspile = false
  if (opts.reuseGenerated) {
    const check = validateStageReuse(workDir, 'transpile', { ...commonExpected, dependencies: { upstream_manifest_sha256: null } }, {
      stageDir: generatedDir,
      stderrPath: transpileStderrPath,
    })
    if (check.ok) {
      reusedTranspile = true
      transpileManifestSha = check.manifest_sha256
      result.transpile = {
        status: 'reused',
        manifest_sha256: transpileManifestSha,
        timing_status: check.timing.status,
        wall_ms: check.timing.wall_ms,
        user_ms: check.timing.user_ms,
        sys_ms: check.timing.sys_ms,
        max_rss_bytes: check.timing.max_rss_bytes,
      }
    } else if (opts.strictReuse) {
      throw new Error(`--strict-reuse rejected transpile cache: ${check.reason}`)
    } else {
      process.stderr.write(`[duckdb] transpile cache invalidated: ${check.reason}\n`)
    }
  }

  if (!reusedTranspile) {
    const preTel = collectSystemTelemetry(workDir)
    rmSync(generatedDir, { recursive: true, force: true })
    const cliArgs = [wasmPath, generatedDir, 'audit/duckdb']
    if (opts.ssaSimplify !== 'default') {
      cliArgs.unshift(`--ssa-simplify=${opts.ssaSimplify}`)
    }
    const tr = runTimed(cli, cliArgs)
    writeFileSync(join(workDir, 'transpile.stdout'), tr.stdout)
    writeFileSync(transpileStderrPath, tr.stderr)
    const parsed = parseTimeOutput(tr.stderr)
    const postTel = collectSystemTelemetry(workDir)
    result.transpile = {
      status: tr.status === 0 ? 'ok' : 'failed',
      exit_code: tr.status,
      wall_ms: parsed.wall_ms ?? tr.ms,
      user_ms: parsed.user_ms,
      sys_ms: parsed.sys_ms,
      max_rss_bytes: parsed.max_rss_bytes,
      cli_build_ms: cliBuild.ms,
      cli_applied: parseCliApplied(tr.stdout),
      stdout_tail: tr.stdout.trim().split('\n').slice(-4),
    }
    must(tr, 'DuckDB transpile')
    const tree = hashDirectoryTree(generatedDir, {
      requiredFiles: ['moon.mod', 'w2m_meta.json', 'boot/module.mbt', 'boot/register.mbt'],
    })
    const written = writeStageManifest(workDir, 'transpile', {
      status: 'complete',
      completed_at_utc: new Date().toISOString(),
      ...commonExpected,
      dependencies: { upstream_manifest_sha256: null },
      artifacts: { root: 'generated', ...tree },
      timing: {
        status: 'fresh',
        wall_ms: result.transpile.wall_ms,
        user_ms: result.transpile.user_ms,
        sys_ms: result.transpile.sys_ms,
        max_rss_bytes: result.transpile.max_rss_bytes,
        source_log_sha256: sha256File(transpileStderrPath),
      },
      telemetry: { pre: preTel, post: postTel },
    })
    transpileManifestSha = written.sha256
    result.transpile.manifest_sha256 = transpileManifestSha
  }
  result.sizes = { generated: treeStats(generatedDir) }

  // 4 + 5. MoonBit compile and split JS build (independently validated via upstream manifest hash)
  if (!opts.skipSplit) {
    const compileStderrPath = join(workDir, 'moon_compile.stderr')
    const splitStderrPath = join(workDir, 'split.stderr')
    let splitValid = false
    if (opts.reuseSplit) {
      const compileCheck = validateStageReuse(
        workDir,
        'moon-build',
        { ...commonExpected, dependencies: { upstream_manifest_sha256: transpileManifestSha } },
        { stageDir: join(generatedDir, '_build', opts.target, 'release', 'build'), excludeDirs: [], stderrPath: compileStderrPath },
      )
      if (compileCheck.ok) {
        const splitCheck = validateStageReuse(
          workDir,
          'split-esm',
          { ...commonExpected, dependencies: { upstream_manifest_sha256: compileCheck.manifest_sha256 } },
          { stageDir: splitDir, excludeDirs: [], stderrPath: splitStderrPath },
        )
        if (splitCheck.ok) {
          splitValid = true
          result.compile = {
            status: 'reused',
            manifest_sha256: compileCheck.manifest_sha256,
            timing_status: compileCheck.timing.status,
            wall_ms: compileCheck.timing.wall_ms,
            user_ms: compileCheck.timing.user_ms,
            sys_ms: compileCheck.timing.sys_ms,
            max_rss_bytes: compileCheck.timing.max_rss_bytes,
          }
          result.split = {
            status: 'reused',
            manifest_sha256: splitCheck.manifest_sha256,
            timing_status: splitCheck.timing.status,
            wall_ms: splitCheck.timing.wall_ms,
            user_ms: splitCheck.timing.user_ms,
            sys_ms: splitCheck.timing.sys_ms,
            max_rss_bytes: splitCheck.timing.max_rss_bytes,
          }
        } else if (opts.strictReuse) {
          throw new Error(`--strict-reuse rejected split-esm cache: ${splitCheck.reason}`)
        } else {
          process.stderr.write(`[duckdb] split-esm cache invalidated: ${splitCheck.reason}\n`)
        }
      } else if (opts.strictReuse) {
        throw new Error(`--strict-reuse rejected moon-build cache: ${compileCheck.reason}`)
      } else {
        process.stderr.write(`[duckdb] moon-build cache invalidated: ${compileCheck.reason}\n`)
      }
    }

    if (!splitValid) {
      rmSync(splitDir, { recursive: true, force: true })
      const splitToolBuild = must(run('moon', ['build', '--target', 'native', '--release', 'tools/build_split_js']), 'build_split_js build')
      const preCompile = collectSystemTelemetry(workDir)
      const compile = runTimed('moon', ['build', '--target', opts.target, '--release'], generatedDir)
      writeFileSync(compileStderrPath, compile.stderr)
      const cp = parseTimeOutput(compile.stderr)
      const postCompile = collectSystemTelemetry(workDir)
      result.compile = {
        status: compile.status === 0 ? 'ok' : 'failed',
        wall_ms: cp.wall_ms ?? compile.ms,
        user_ms: cp.user_ms,
        sys_ms: cp.sys_ms,
        max_rss_bytes: cp.max_rss_bytes,
        tool_build_ms: splitToolBuild.ms,
      }
      must(compile, `moon build --target ${opts.target} --release`)
      const buildOutDir = join(generatedDir, '_build', opts.target, 'release', 'build')
      const compileTree = hashDirectoryTree(buildOutDir, {
        excludeDirs: [],
        pred: (full) => full.endsWith('.core') || full.endsWith('.js') || full.endsWith('.wasm'),
        requiredFiles: ['rt/rt.core'],
      })
      const compileManifest = writeStageManifest(workDir, 'moon-build', {
        status: 'complete',
        completed_at_utc: new Date().toISOString(),
        ...commonExpected,
        dependencies: { upstream_manifest_sha256: transpileManifestSha },
        artifacts: { root: `generated/_build/${opts.target}/release/build`, ...compileTree },
        timing: {
          status: 'fresh',
          wall_ms: result.compile.wall_ms,
          user_ms: result.compile.user_ms,
          sys_ms: result.compile.sys_ms,
          max_rss_bytes: result.compile.max_rss_bytes,
          source_log_sha256: sha256File(compileStderrPath),
        },
        telemetry: { pre: preCompile, post: postCompile },
      })
      result.compile.manifest_sha256 = compileManifest.sha256

      const preSplit = collectSystemTelemetry(workDir)
      const split = runTimed('moon', ['run', '--target', 'native', '--release', 'tools/build_split_js', '--', generatedDir, splitDir])
      writeFileSync(join(workDir, 'split.stdout'), split.stdout)
      writeFileSync(splitStderrPath, split.stderr)
      const sp = parseTimeOutput(split.stderr)
      const postSplit = collectSystemTelemetry(workDir)
      result.split = {
        status: split.status === 0 ? 'ok' : 'failed',
        wall_ms: sp.wall_ms ?? split.ms,
        user_ms: sp.user_ms,
        sys_ms: sp.sys_ms,
        max_rss_bytes: sp.max_rss_bytes,
        stdout_tail: split.stdout.trim().split('\n').slice(-4),
      }
      must(split, 'build_split_js')
      const splitTree = hashDirectoryTree(splitDir, {
        excludeDirs: [],
        requiredFiles: ['index.mjs'],
      })
      const splitManifest = writeStageManifest(workDir, 'split-esm', {
        status: 'complete',
        completed_at_utc: new Date().toISOString(),
        ...commonExpected,
        dependencies: { upstream_manifest_sha256: compileManifest.sha256 },
        artifacts: { root: 'split', ...splitTree },
        timing: {
          status: 'fresh',
          wall_ms: result.split.wall_ms,
          user_ms: result.split.user_ms,
          sys_ms: result.split.sys_ms,
          max_rss_bytes: result.split.max_rss_bytes,
          source_log_sha256: sha256File(splitStderrPath),
        },
        telemetry: { pre: preSplit, post: postSplit },
      })
      result.split.manifest_sha256 = splitManifest.sha256
    }

    const artifactFiles = walkFiles(splitDir, (p) => p.endsWith('.mjs') || p.endsWith('.js'))
    const sizes = { files: artifactFiles.length, bytes: 0, gzip_bytes: null, brotli_bytes: null }
    for (const f of artifactFiles) sizes.bytes += statSync(f).size
    if (!opts.skipCompress) {
      const tc0 = performance.now()
      sizes.gzip_bytes = await compressedTotal(artifactFiles, () => createGzip({ level: 9 }))
      sizes.gzip_ms = performance.now() - tc0
      const tc1 = performance.now()
      sizes.brotli_bytes = await compressedTotal(artifactFiles, () =>
        createBrotliCompress({ params: { [zlibConstants.BROTLI_PARAM_QUALITY]: 5 } }),
      )
      sizes.brotli_ms = performance.now() - tc1
      sizes.compression_note = 'gzip level 9; brotli quality 5; per-file streamed sum, no tar overhead'
    }
    result.sizes.artifact = sizes
  }

  // 6. SQL workload in a fresh process
  const sqlJson = join(workDir, 'sql_results.json')
  const sqlScript = join(root, 'tools/phase20/duckdb_sql_workload.mjs')
  if (existsSync(join(splitDir, 'index.mjs'))) {
    const sqlArgs = [sqlScript, wasmPath, generatedDir, splitDir, pkgDir, sqlJson, '--iters', String(opts.iters), '--warmup', String(opts.warmup)]
    const sqlRun = runTimed(process.execPath, sqlArgs)
    writeFileSync(join(workDir, 'sql.stdout'), sqlRun.stdout)
    writeFileSync(join(workDir, 'sql.stderr'), sqlRun.stderr)
    const parsed = parseTimeOutput(sqlRun.stderr)
    let sql = null
    if (existsSync(sqlJson)) sql = JSON.parse(readFileSync(sqlJson, 'utf8'))
    result.sql = {
      status: sqlRun.status === 0 && sql?.status === 'PASS' ? 'PASS' : 'FAIL',
      exit_code: sqlRun.status,
      process_wall_ms: parsed.wall_ms ?? sqlRun.ms,
      process_user_ms: parsed.user_ms,
      process_sys_ms: parsed.sys_ms,
      process_max_rss_bytes: parsed.max_rss_bytes,
      stdout_tail: sqlRun.stdout.trim().split('\n').slice(-3),
      stderr_tail: sqlRun.stderr.trim().split('\n').slice(-5),
      result: sql,
    }
  } else {
    result.sql = { status: 'not_run', reason: 'split/index.mjs not present' }
  }

  // 7. optional Node CPU profile of the SQL workload with Wasm function reverse-mapping
  if (opts.profile && existsSync(join(splitDir, 'index.mjs'))) {
    mkdirSync(profileDir, { recursive: true })
    const funcMap = buildFuncReverseMap(generatedDir)
    writeFileSync(join(profileDir, 'func_map.json'), JSON.stringify(funcMap, null, 2))
    const profName = 'duckdb_sql.cpuprofile'
    const profArgs = [
      '--cpu-prof',
      `--cpu-prof-dir=${profileDir}`,
      `--cpu-prof-name=${profName}`,
      sqlScript,
      wasmPath,
      generatedDir,
      splitDir,
      pkgDir,
      join(profileDir, 'profile_sql_results.json'),
      '--iters',
      String(Math.max(3, Math.min(opts.iters, 5))),
      '--warmup',
      String(opts.warmup),
    ]
    const p = run(process.execPath, profArgs)
    if (p.status !== 0) {
      result.profile = { status: 'failed', stderr_tail: p.stderr.trim().split('\n').slice(-5) }
    } else {
      const profile = JSON.parse(readFileSync(join(profileDir, profName), 'utf8'))
      const agg = aggregateProfile(profile, {
        limit: 40,
        resolveWasmFunc: (frame) => lookupGeneratedFunc(funcMap, frame),
      })
      writeFileSync(join(profileDir, 'duckdb_sql.summary.json'), JSON.stringify(agg, null, 2))
      result.profile = {
        status: 'ok',
        file: 'profiles/duckdb_sql.cpuprofile',
        func_map_entries: Object.keys(funcMap).length,
        total_us: agg.total_us,
        categories: agg.categories,
        top_functions: agg.functions.slice(0, 20),
      }
    }
  }

  result.env.loadavg_end = loadavg()
  result.env.telemetry_end = collectSystemTelemetry(workDir)
  writeFileSync(join(workDir, 'duckdb_results.json'), JSON.stringify(result, null, 2) + '\n')
  console.log(
    `[duckdb] transpile=${result.transpile.status} compile=${result.compile?.status ?? '-'} split=${result.split?.status ?? '-'} sql=${result.sql.status} artifact=${result.sizes.artifact?.bytes ?? '-'}B`,
  )
} finally {
  process.off('SIGINT', onSignal)
  process.off('SIGTERM', onSignal)
  lock.release()
}
