// Phase 20 DuckDB-Wasm (base) benchmark runner.
//
// Pipeline (all under --work-dir, default .local/phase20-a/duckdb):
//   1. fetch + SHA-256 verify the pinned official duckdb-base.wasm
//   2. install the pinned npm host package and apache-arrow into pkg/
//   3. transpile the engine with cmd/main --target native --release, timed by
//      /usr/bin/time -l (wall/user/sys/max RSS)
//   4. moon build --target js --release on the generated project (compile time)
//   5. tools/build_split_js (unmodified) to ESM chunks (link/build time)
//   6. run the SQL workload in a fresh Node process and verify every result
//      against a JS oracle; measure runtime init and per-query steady time
//   7. report generated source / artifact sizes, gzip and brotli sizes
//
// Existing stages can be reused with --reuse-generated / --reuse-split so a
// slow transpile is not repeated while iterating on SQL measurements.
//
// Usage:
//   node tools/phase20/duckdb.mjs [--work-dir .local/phase20-a/duckdb]
//     [--cache .local/phase20-a/fixtures] [--iters 10] [--warmup 1]
//     [--reuse-generated] [--reuse-split] [--skip-split] [--skip-compress]
//     [--profile]
import { spawnSync } from 'node:child_process'
import { createReadStream, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { Writable } from 'node:stream'
import { pipeline } from 'node:stream/promises'
import { createBrotliCompress, createGzip, constants as zlibConstants } from 'node:zlib'
import { cpus, loadavg, platform, arch } from 'node:os'
import { join, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'
import { aggregateProfile, parseCliApplied, parseTimeOutput, sha256File, summarize } from './lib.mjs'
import { fetchFixture, fixturePath } from './fixtures.mjs'

const root = resolve(import.meta.dirname, '../..')
const argv = process.argv.slice(2)
const opts = {
  workDir: '.local/phase20-a/duckdb',
  cache: '.local/phase20-a/fixtures',
  iters: 10,
  warmup: 1,
  reuseGenerated: false,
  reuseSplit: false,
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
  else if (a === '--reuse-generated') opts.reuseGenerated = true
  else if (a === '--reuse-split') opts.reuseSplit = true
  else if (a === '--skip-split') opts.skipSplit = true
  else if (a === '--skip-compress') opts.skipCompress = true
  else if (a === '--profile') opts.profile = true
  else throw new Error(`unknown argument: ${a}`)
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

const env = {
  timestamp_utc: new Date().toISOString(),
  node: process.version,
  v8: process.versions.v8,
  moon: run('moon', ['version']).stdout.trim(),
  platform: platform(),
  arch: arch(),
  cpu_model: cpus()[0]?.model ?? 'unknown',
  loadavg_start: loadavg(),
  options: opts,
}
const result = { schema: 'unwasm-phase20-duckdb-v1', env, fixture: null, transpile: null, compile: null, split: null, sizes: null, sql: null, profile: null }

// 1. fixture
const fx = fetchFixture(cache, 'duckdb-base')
const wasmPath = fixturePath(cache, 'duckdb-base')
result.fixture = {
  name: 'duckdb-base',
  package: '@duckdb/duckdb-wasm',
  version: '1.33.1-dev128.0',
  license: 'MIT',
  source: 'https://registry.npmjs.org/@duckdb/duckdb-wasm/-/duckdb-wasm-1.33.1-dev128.0.tgz',
  bytes: fx.bytes,
  sha256: fx.sha256,
}

// 2. npm host package (upstream Emscripten glue + Arrow adapter)
const tgz = join(cache, 'duckdb-wasm-1.33.1-dev128.0.tgz')
const installedWasm = join(pkgDir, 'node_modules/@duckdb/duckdb-wasm/dist/duckdb-base.wasm')
let pkgInstall = { status: 'reused' }
if (!existsSync(installedWasm) || sha256File(installedWasm) !== fx.sha256) {
  mkdirSync(pkgDir, { recursive: true })
  writeFileSync(join(pkgDir, 'package.json'), '{"private":true}\n')
  const npm = must(
    run('npm', ['install', '--prefix', pkgDir, '--cache', join(pkgDir, 'npm-cache'), '--no-fund', '--no-audit', '--no-save', '--ignore-scripts', tgz, 'apache-arrow@17.0.0']),
    'npm install duckdb host',
  )
  pkgInstall = { status: 'installed', wall_ms: npm.ms }
}
result.npm_host = { ...pkgInstall, arrow: 'apache-arrow@17.0.0', node_blocking: 'dist/duckdb-node-blocking.cjs' }

// 3. transpile
const cli = join(root, '_build/native/release/build/cmd/main/main.exe')
if (!opts.reuseGenerated || !existsSync(join(generatedDir, 'moon.mod'))) {
  const cliBuild = must(run('moon', ['build', '--target', 'native', '--release', 'cmd/main']), 'CLI release build')
  rmSync(generatedDir, { recursive: true, force: true })
  const tr = run('/usr/bin/time', ['-l', cli, wasmPath, generatedDir, 'audit/duckdb'])
  writeFileSync(join(workDir, 'transpile.stdout'), tr.stdout)
  writeFileSync(join(workDir, 'transpile.stderr'), tr.stderr)
  const parsed = parseTimeOutput(tr.stderr)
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
} else {
  const stderrPath = join(workDir, 'transpile.stderr')
  const parsed = existsSync(stderrPath) ? parseTimeOutput(readFileSync(stderrPath, 'utf8')) : {}
  result.transpile = {
    status: 'reused',
    wall_ms: parsed.wall_ms,
    user_ms: parsed.user_ms,
    sys_ms: parsed.sys_ms,
    max_rss_bytes: parsed.max_rss_bytes,
    note: 'generated directory reused; timing parsed from transpile.stderr when present',
  }
}
result.sizes = { generated: treeStats(generatedDir) }

// 4 + 5. MoonBit compile and split JS build
if (!opts.skipSplit) {
  if (!opts.reuseSplit || !existsSync(join(splitDir, 'index.mjs'))) {
    rmSync(splitDir, { recursive: true, force: true })
    const splitToolBuild = must(run('moon', ['build', '--target', 'native', '--release', 'tools/build_split_js']), 'build_split_js build')
    // The generated project's JS .core files are the MoonBit compile phase.
    const compile = run('/usr/bin/time', ['-l', 'moon', 'build', '--target', 'js', '--release'], generatedDir)
    writeFileSync(join(workDir, 'moon_compile.stderr'), compile.stderr)
    const cp = parseTimeOutput(compile.stderr)
    result.compile = {
      status: compile.status === 0 ? 'ok' : 'failed',
      wall_ms: cp.wall_ms ?? compile.ms,
      user_ms: cp.user_ms,
      sys_ms: cp.sys_ms,
      max_rss_bytes: cp.max_rss_bytes,
      tool_build_ms: splitToolBuild.ms,
    }
    must(compile, 'moon build --target js --release')
    const split = run('/usr/bin/time', ['-l', 'moon', 'run', '--target', 'native', '--release', 'tools/build_split_js', '--', generatedDir, splitDir])
    writeFileSync(join(workDir, 'split.stdout'), split.stdout)
    writeFileSync(join(workDir, 'split.stderr'), split.stderr)
    const sp = parseTimeOutput(split.stderr)
    result.split = {
      status: split.status === 0 ? 'ok' : 'failed',
      wall_ms: sp.wall_ms ?? split.ms,
      user_ms: sp.user_ms,
      sys_ms: sp.sys_ms,
      max_rss_bytes: sp.max_rss_bytes,
      stdout_tail: split.stdout.trim().split('\n').slice(-4),
    }
    must(split, 'build_split_js')
  } else {
    result.split = { status: 'reused', note: 'existing split directory reused' }
    if (existsSync(join(workDir, 'moon_compile.stderr'))) {
      const cp = parseTimeOutput(readFileSync(join(workDir, 'moon_compile.stderr'), 'utf8'))
      result.compile = { status: 'reused', wall_ms: cp.wall_ms, user_ms: cp.user_ms, sys_ms: cp.sys_ms, max_rss_bytes: cp.max_rss_bytes }
    }
    if (existsSync(join(workDir, 'split.stderr'))) {
      const sp = parseTimeOutput(readFileSync(join(workDir, 'split.stderr'), 'utf8'))
      result.split = { status: 'reused', wall_ms: sp.wall_ms, user_ms: sp.user_ms, sys_ms: sp.sys_ms, max_rss_bytes: sp.max_rss_bytes }
    }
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
  const sqlRun = run('/usr/bin/time', ['-l', process.execPath, ...sqlArgs])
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

// 7. optional Node CPU profile of the SQL workload
if (opts.profile && existsSync(join(splitDir, 'index.mjs'))) {
  mkdirSync(profileDir, { recursive: true })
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
    const agg = aggregateProfile(profile)
    writeFileSync(join(profileDir, 'duckdb_sql.summary.json'), JSON.stringify(agg, null, 2))
    result.profile = { status: 'ok', file: 'profiles/duckdb_sql.cpuprofile', total_us: agg.total_us, categories: agg.categories, top_functions: agg.functions.slice(0, 25) }
  }
}

result.env.loadavg_end = loadavg()
writeFileSync(join(workDir, 'duckdb_results.json'), JSON.stringify(result, null, 2) + '\n')
console.log(
  `[duckdb] transpile=${result.transpile.status} compile=${result.compile?.status ?? '-'} split=${result.split?.status ?? '-'} sql=${result.sql.status} artifact=${result.sizes.artifact?.bytes ?? '-'}B`,
)
