// Phase 20 unkernel lane.
//
// What is measured here without extra host assets:
//   - fixture fetch + SHA-256 verification (pithings/unkernel release asset)
//   - transpile wall time and peak RSS of cmd/main (release)
//   - generated source size (files, bytes) and, if present, data.bin size
//   - optional native host build + boot only when an initrd is supplied
//     (--initrd <initrd.bin>), using examples/unkernel_boot unchanged.
//
// The release does not ship initrd.bin, and examples/unkernel_boot needs one
// to reach a shell. Without --initrd the boot phase is recorded as not_run
// with that reason instead of being reported as a failure of the compiler.
//
// Usage:
//   node tools/phase20/unkernel.mjs [--out-dir .local/phase20-a/unkernel]
//     [--cache .local/phase20-a/fixtures] [--reuse-generated] [--initrd path]
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { cpus, loadavg, platform, arch, totalmem } from 'node:os'
import { join, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'
import { parseTimeOutput, sha256File, summarize } from './lib.mjs'
import { fetchFixture, fixturePath } from './fixtures.mjs'

const root = resolve(import.meta.dirname, '../..')
const argv = process.argv.slice(2)
const opts = {
  outDir: '.local/phase20-a/unkernel',
  cache: '.local/phase20-a/fixtures',
  reuseGenerated: false,
  initrd: null,
}
for (let i = 0; i < argv.length; i++) {
  const a = argv[i]
  if (a === '--out-dir') opts.outDir = argv[++i]
  else if (a === '--cache') opts.cache = argv[++i]
  else if (a === '--reuse-generated') opts.reuseGenerated = true
  else if (a === '--initrd') opts.initrd = argv[++i]
  else throw new Error(`unknown argument: ${a}`)
}
const outDir = resolve(root, opts.outDir)
const cache = resolve(root, opts.cache)
mkdirSync(outDir, { recursive: true })

function run(cmd, args, cwd = root, extra = {}) {
  const t0 = performance.now()
  const res = spawnSync(cmd, args, { cwd, encoding: 'utf8', maxBuffer: 512 * 1024 * 1024, ...extra })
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
  v8: process.versions.v8,
  moon: run('moon', ['version']).stdout.trim(),
  platform: platform(),
  arch: arch(),
  cpu_model: cpus()[0]?.model ?? 'unknown',
  total_mem_bytes: totalmem(),
  loadavg_start: loadavg(),
}

const fx = fetchFixture(cache, 'unkernel-up')
const wasmPath = fixturePath(cache, 'unkernel-up')
const genDir = join(outDir, 'generated')

let transpile = null
if (opts.reuseGenerated && existsSync(join(genDir, 'moon.mod'))) {
  transpile = { status: 'reused', note: 'existing generated directory reused; no timing taken' }
} else {
  rmSync(genDir, { recursive: true, force: true })
  const cliBuild = run('moon', ['build', '--target', 'native', '--release', 'cmd/main'])
  if (cliBuild.status !== 0) throw new Error(`CLI build failed: ${cliBuild.stderr}`)
  const cli = join(root, '_build/native/release/build/cmd/main/main.exe')
  const timeCmd = existsSync('/usr/bin/time') ? ['/usr/bin/time', '-l', cli, wasmPath, genDir, 'audit/unkernel'] : [cli, wasmPath, genDir, 'audit/unkernel']
  const tr = run(timeCmd[0], timeCmd.slice(1))
  writeFileSync(join(outDir, 'transpile.stdout'), tr.stdout)
  writeFileSync(join(outDir, 'transpile.stderr'), tr.stderr)
  const parsed = parseTimeOutput(tr.stderr)
  transpile = {
    status: tr.status === 0 ? 'ok' : 'failed',
    exit_code: tr.status,
    wall_ms: parsed.wall_ms ?? tr.ms,
    user_ms: parsed.user_ms,
    sys_ms: parsed.sys_ms,
    max_rss_bytes: parsed.max_rss_bytes,
    cli_build_ms: cliBuild.ms,
    stdout_tail: tr.stdout.trim().split('\n').slice(-5),
    stderr_tail: tr.stderr.trim().split('\n').slice(-5),
  }
  if (tr.status !== 0) {
    writeFileSync(join(outDir, 'unkernel_results.json'), JSON.stringify({ schema: 'unwasm-phase20-unkernel-v1', env, fixture: fx, transpile, boot: { status: 'not_run', reason: 'transpile failed' } }, null, 2))
    throw new Error(`unkernel transpile failed (exit ${tr.status}); see ${join(outDir, 'transpile.stderr')}`)
  }
}

const generated = treeStats(genDir)
const dataBin = join(genDir, 'data.bin')
const data = existsSync(dataBin) ? { bytes: statSync(dataBin).size, sha256: sha256File(dataBin) } : null

// Optional converted boot. This path needs an initrd built elsewhere; it is
// not exercised by the Phase 20 report when initrd.bin is unavailable.
const boot = { status: 'not_run', reason: 'examples/unkernel_boot requires initrd.bin, which the unkernel release does not ship' }
if (opts.initrd) {
  const initrd = resolve(root, opts.initrd)
  if (!existsSync(initrd)) throw new Error(`initrd not found: ${initrd}`)
  const bootDir = join(genDir, 'cmd/boot')
  mkdirSync(bootDir, { recursive: true })
  for (const f of readdirSync(join(root, 'examples/unkernel_boot'))) {
    const src = join(root, 'examples/unkernel_boot', f)
    if (!statSync(src).isFile()) continue
    const name = f === 'moon.pkg.template' ? 'moon.pkg' : f
    writeFileSync(join(bootDir, name), readFileSync(src))
  }
  const outBin = join(outDir, 'moon-linux')
  const build = run('moon', ['run', '--target', 'native', '--release', 'tools/build_split_native', '--', genDir, outBin, '--single-binary', '--embed-initrd', initrd, '--strip'], root)
  writeFileSync(join(outDir, 'boot_build.stdout'), build.stdout)
  writeFileSync(join(outDir, 'boot_build.stderr'), build.stderr)
  boot.build = { status: build.status === 0 ? 'ok' : 'failed', wall_ms: build.ms, stdout_tail: build.stdout.trim().split('\n').slice(-5) }
  if (build.status === 0 && existsSync(outBin)) {
    const samples = []
    for (let i = 0; i < 3; i++) {
      const r = spawnSync(outBin, [], { cwd: outDir, input: 'echo phase20-ok; uname -a; poweroff\n', encoding: 'utf8', timeout: 120000, maxBuffer: 64 * 1024 * 1024 })
      samples.push({ exit_code: r.status, signal: r.signal, stdout_tail: (r.stdout ?? '').trim().split('\n').slice(-8), reached_shell: /phase20-ok/.test(r.stdout ?? '') })
    }
    boot = { status: samples.length > 0 && samples.every((s) => s.reached_shell) ? 'ok' : 'failed', samples }
  }
}

const result = {
  schema: 'unwasm-phase20-unkernel-v1',
  env,
  fixture: { ...fx, path: undefined },
  transpile,
  generated,
  data_bin: data,
  boot,
  not_run: [
    'converted boot to shell (initrd.bin not shipped by upstream release)',
    'deterministic guest workload / i64 / memory load on converted lane',
    'converted peak guest memory (no converted boot)',
  ],
}
result.env.loadavg_end = loadavg()
writeFileSync(join(outDir, 'unkernel_results.json'), JSON.stringify(result, null, 2) + '\n')
console.log(
  `[unkernel] transpile=${transpile.status} wall=${transpile.wall_ms?.toFixed(0) ?? '-'}ms rss=${transpile.max_rss_bytes ?? '-'}B generated=${generated.bytes}B (${generated.mbt_files} mbt) boot=${boot.status}`,
)
