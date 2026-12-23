// Generic Phase 20 real-world transpile/size probe.
//
// Measures transpile wall time + peak RSS and generated source size for any
// pinned fixture, optionally followed by the MoonBit JS compile and split-ESM
// build. Runtime/SQL semantics are only exercised by the dedicated duckdb and
// unkernel runners; this probe records what could and could not be built.
//
// Usage:
//   node tools/phase20/transpile_probe.mjs <fixture> [--out-dir dir]
//     [--cache dir] [--build-js] [--reuse-generated]
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { cpus, loadavg, platform, arch } from 'node:os'
import { join, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'
import { parseTimeOutput } from './lib.mjs'
import { FIXTURES, fetchFixture, fixturePath } from './fixtures.mjs'

const root = resolve(import.meta.dirname, '../..')
const argv = process.argv.slice(2)
const opts = { outDir: null, cache: '.local/phase20-a/fixtures', buildJs: false, reuseGenerated: false }
const positional = []
for (let i = 0; i < argv.length; i++) {
  const a = argv[i]
  if (a === '--out-dir') opts.outDir = argv[++i]
  else if (a === '--cache') opts.cache = argv[++i]
  else if (a === '--build-js') opts.buildJs = true
  else if (a === '--reuse-generated') opts.reuseGenerated = true
  else if (a.startsWith('-')) throw new Error(`unknown argument: ${a}`)
  else positional.push(a)
}
const name = positional[0]
if (!name || !FIXTURES[name]) throw new Error(`usage: transpile_probe.mjs <${Object.keys(FIXTURES).join('|')}> [options]`)
const outDir = resolve(root, opts.outDir ?? `.local/phase20-a/probe/${name}`)
const cache = resolve(root, opts.cache)
mkdirSync(outDir, { recursive: true })
const genDir = join(outDir, 'generated')
const splitDir = join(outDir, 'split')

function run(cmd, args, cwd = root, extra = {}) {
  const t0 = performance.now()
  const res = spawnSync(cmd, args, { cwd, encoding: 'utf8', maxBuffer: 1024 * 1024 * 1024, ...extra })
  return { status: res.status, stdout: res.stdout ?? '', stderr: res.stderr ?? '', ms: performance.now() - t0 }
}

function treeStats(dir) {
  let bytes = 0
  let files = 0
  let mbtBytes = 0
  let mbtFiles = 0
  let largest = { path: null, bytes: 0 }
  const stack = [dir]
  while (stack.length) {
    const d = stack.pop()
    for (const ent of readdirSync(d, { withFileTypes: true })) {
      const full = join(d, ent.name)
      if (ent.isDirectory()) {
        if (ent.name === '_build' || ent.name === 'node_modules' || ent.name === '.git') continue
        stack.push(full)
      } else {
        const st = statSync(full)
        bytes += st.size
        files++
        if (st.size > largest.bytes) largest = { path: full.slice(dir.length + 1), bytes: st.size }
        if (ent.name.endsWith('.mbt')) {
          mbtBytes += st.size
          mbtFiles++
        }
      }
    }
  }
  return { bytes, files, mbt_bytes: mbtBytes, mbt_files: mbtFiles, largest_file: largest }
}

const env = {
  timestamp_utc: new Date().toISOString(),
  node: process.version,
  moon: run('moon', ['version']).stdout.trim(),
  platform: platform(),
  arch: arch(),
  cpu_model: cpus()[0]?.model ?? 'unknown',
  loadavg_start: loadavg(),
}
const fx = fetchFixture(cache, name)
const wasmPath = fixturePath(cache, name)
const result = { schema: 'unwasm-phase20-probe-v1', env, fixture: { name, ...FIXTURES[name], path: undefined, verified_sha256: fx.sha256 }, transpile: null, generated: null, compile: null, split: null, not_run: [] }

const cli = join(root, '_build/native/release/build/cmd/main/main.exe')
if (!opts.reuseGenerated || !existsSync(join(genDir, 'moon.mod'))) {
  const cliBuild = run('moon', ['build', '--target', 'native', '--release', 'cmd/main'])
  if (cliBuild.status !== 0) throw new Error(`CLI build failed: ${cliBuild.stderr}`)
  rmSync(genDir, { recursive: true, force: true })
  const tr = run('/usr/bin/time', ['-l', cli, wasmPath, genDir, `audit/${name.replace(/[^a-z0-9]/g, '_')}`])
  writeFileSync(join(outDir, 'transpile.stdout'), tr.stdout)
  writeFileSync(join(outDir, 'transpile.stderr'), tr.stderr)
  const p = parseTimeOutput(tr.stderr)
  result.transpile = {
    status: tr.status === 0 ? 'ok' : 'failed',
    exit_code: tr.status,
    wall_ms: p.wall_ms ?? tr.ms,
    user_ms: p.user_ms,
    sys_ms: p.sys_ms,
    max_rss_bytes: p.max_rss_bytes,
    cli_build_ms: cliBuild.ms,
    stdout_tail: tr.stdout.trim().split('\n').slice(-5),
    stderr_tail: tr.stderr.trim().split('\n').slice(-5),
  }
} else {
  result.transpile = { status: 'reused' }
}
if (existsSync(genDir)) result.generated = treeStats(genDir)

if (opts.buildJs && result.transpile.status !== 'failed') {
  const compile = run('/usr/bin/time', ['-l', 'moon', 'build', '--target', 'js', '--release'], genDir)
  writeFileSync(join(outDir, 'moon_compile.stderr'), compile.stderr)
  const cp = parseTimeOutput(compile.stderr)
  result.compile = {
    status: compile.status === 0 ? 'ok' : 'failed',
    wall_ms: cp.wall_ms ?? compile.ms,
    user_ms: cp.user_ms,
    sys_ms: cp.sys_ms,
    max_rss_bytes: cp.max_rss_bytes,
    stderr_tail: compile.stderr.trim().split('\n').slice(-8),
  }
  if (compile.status === 0) {
    rmSync(splitDir, { recursive: true, force: true })
    const split = run('/usr/bin/time', ['-l', 'moon', 'run', '--target', 'native', '--release', 'tools/build_split_js', '--', genDir, splitDir])
    writeFileSync(join(outDir, 'split.stdout'), split.stdout)
    writeFileSync(join(outDir, 'split.stderr'), split.stderr)
    const sp = parseTimeOutput(split.stderr)
    result.split = {
      status: split.status === 0 ? 'ok' : 'failed',
      wall_ms: sp.wall_ms ?? split.ms,
      user_ms: sp.user_ms,
      sys_ms: sp.sys_ms,
      max_rss_bytes: sp.max_rss_bytes,
      stdout_tail: split.stdout.trim().split('\n').slice(-4),
    }
    if (split.status === 0) {
      let bytes = 0
      let files = 0
      for (const ent of readdirSync(splitDir, { withFileTypes: true })) {
        if (ent.isFile() && (ent.name.endsWith('.mjs') || ent.name.endsWith('.js'))) {
          bytes += statSync(join(splitDir, ent.name)).size
          files++
        }
      }
      result.split.artifact = { files, bytes }
    }
  }
  result.not_run.push('runtime execution (no SQL/runtime workload is implemented for this fixture in Phase 20)')
} else {
  result.not_run.push('MoonBit JS compile and split-ESM build (not requested: pass --build-js)')
  result.not_run.push('runtime execution')
}

result.env.loadavg_end = loadavg()
writeFileSync(join(outDir, 'probe_results.json'), JSON.stringify(result, null, 2) + '\n')
console.log(
  `[probe] ${name} transpile=${result.transpile.status} wall=${result.transpile.wall_ms?.toFixed(0) ?? '-'}ms rss=${result.transpile.max_rss_bytes ?? '-'}B generated=${result.generated?.bytes ?? '-'}B compile=${result.compile?.status ?? '-'} split=${result.split?.status ?? '-'}`,
)
