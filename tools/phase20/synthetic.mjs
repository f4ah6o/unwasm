// Phase 20 synthetic suite:
//   - core4 + SIMD K1-K4 through the existing tools/perf_compare runner
//     (original Wasm on V8 vs current unwasm wasm and JS bundle targets)
//   - hash_mix (i64 wrap chain) comparing default vs opt-in demand-i64
//   - optional Node CPU profiles of the hash_mix JS bundle
//
// Usage:
//   node tools/phase20/synthetic.mjs [--out-dir .local/phase20-a/synthetic]
//     [--sets 3] [--warmup 5] [--iters 10] [--profile]
//     [--skip-perf-compare] [--skip-hash-mix]
import { execFileSync, spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { cpus, loadavg, platform, arch } from 'node:os'
import { join, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'
import { gzipSync } from 'node:zlib'
import { aggregateProfile, parseCliApplied, sha256File, sha256Hex, summarize } from './lib.mjs'

const root = resolve(import.meta.dirname, '../..')
const argv = process.argv.slice(2)
const opts = {
  outDir: '.local/phase20-a/synthetic',
  sets: 3,
  warmup: 5,
  iters: 10,
  profile: false,
  skipPerfCompare: false,
  skipHashMix: false,
}
for (let i = 0; i < argv.length; i++) {
  const a = argv[i]
  if (a === '--out-dir') opts.outDir = argv[++i]
  else if (a === '--sets') opts.sets = Number(argv[++i])
  else if (a === '--warmup') opts.warmup = Number(argv[++i])
  else if (a === '--iters') opts.iters = Number(argv[++i])
  else if (a === '--profile') opts.profile = true
  else if (a === '--skip-perf-compare') opts.skipPerfCompare = true
  else if (a === '--skip-hash-mix') opts.skipHashMix = true
  else throw new Error(`unknown argument: ${a}`)
}
const outDir = resolve(root, opts.outDir)
mkdirSync(outDir, { recursive: true })

function run(cmd, args, cwd = root, opts2 = {}) {
  const t0 = performance.now()
  const res = spawnSync(cmd, args, {
    cwd,
    encoding: 'utf8',
    maxBuffer: 256 * 1024 * 1024,
    stdio: ['ignore', 'pipe', 'pipe'],
    ...opts2,
  })
  const ms = performance.now() - t0
  if (res.status !== 0) {
    process.stderr.write(`[phase20] command failed (${res.status}): ${cmd} ${args.join(' ')}\n${res.stdout ?? ''}\n${res.stderr ?? ''}\n`)
    throw new Error(`command failed: ${cmd} ${args.join(' ')}`)
  }
  return { stdout: res.stdout ?? '', stderr: res.stderr ?? '', ms }
}

function walk(dir, pred, out = []) {
  for (const ent of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, ent.name)
    if (ent.isDirectory()) {
      if (ent.name === '_build' || ent.name === 'node_modules' || ent.name === '.git') continue
      walk(full, pred, out)
    } else if (pred(full)) out.push(full)
  }
  return out
}

function dirSize(dir) {
  let raw = 0
  let gz = 0
  let count = 0
  for (const f of walk(dir, () => true)) {
    const b = readFileSync(f)
    raw += b.length
    gz += gzipSync(b, { level: 9 }).length
    count++
  }
  return { raw, gz, count }
}

function findWasmTools() {
  for (const c of [process.env.WASM_TOOLS, 'wasm-tools', '/tmp/phase20-tools/wasm-tools'].filter(Boolean)) {
    try {
      const r = spawnSync(c, ['--version'], { encoding: 'utf8' })
      if (r.status === 0) return c
    } catch {}
  }
  return null
}

function compileWat(watPath, wasmPath) {
  const wt = findWasmTools()
  if (wt) {
    run(wt, ['parse', watPath, '-o', wasmPath])
    return { tool: `${wt} parse` }
  }
  const r = spawnSync('wat2wasm', ['--version'], { encoding: 'utf8' })
  if (r.status === 0) {
    run('wat2wasm', [watPath, '-o', wasmPath])
    return { tool: 'wat2wasm' }
  }
  throw new Error('neither wasm-tools nor wat2wasm is available to compile hash_mix.wat')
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
const result = { schema: 'unwasm-phase20-synthetic-v1', env, hash_mix: null, perf_compare: null }

if (!opts.skipHashMix) {
  const work = join(outDir, 'hash_mix')
  rmSync(work, { recursive: true, force: true })
  mkdirSync(work, { recursive: true })
  const wasmPath = join(work, 'hash_mix.wasm')
  const compiled = compileWat(join(root, 'tools/phase20/hash_mix.wat'), wasmPath)
  const origBytes = readFileSync(wasmPath)
  const origMod = new WebAssembly.Module(origBytes)
  const origF = new WebAssembly.Instance(origMod, {}).exports.f
  const N = 20_000_000
  const oracle = origF(N)

  // Build the release CLI once so transpile timing excludes a debug build.
  const cliBuild = run('moon', ['build', '--target', 'native', '--release', 'cmd/main'])
  const cli = join(root, '_build/native/release/build/cmd/main/main.exe')
  const configs = [
    { name: 'default', args: [], expectDemand: false },
    { name: 'demand-i64', args: ['--ssa-simplify=all,loop-guard,loop-unroll-adaptive,demand-i64'], expectDemand: true },
  ]
  const configResults = []
  for (const cfg of configs) {
    const genDir = join(work, `${cfg.name}_gen`)
    const distDir = join(work, `${cfg.name}_js`)
    const t0 = performance.now()
    const tr = run(cli, [wasmPath, genDir, 'test/hashmix', ...cfg.args])
    const transpile_ms = performance.now() - t0
    const mbt = dirSize(genDir)
    const applied = parseCliApplied(tr.stdout)

    // wasm target runner
    mkdirSync(join(genDir, 'runner'), { recursive: true })
    writeFileSync(
      join(genDir, 'runner', 'moon.pkg'),
      'import { "test/hashmix/boot" }\noptions(link: { "wasm": { "exports": ["f:f"] } })\n',
    )
    writeFileSync(
      join(genDir, 'runner', 'run.mbt'),
      'let m : @boot.Module = @boot.Module::new()\npub fn f(n : Int) -> Int { m.f(n) }\n',
    )
    const b0 = performance.now()
    run('moon', ['build', '--target', 'wasm', '--release', 'runner'], genDir)
    const wasm_build_ms = performance.now() - b0
    const rel = readdirSync(genDir, { recursive: true }).map(String).find((p) => p.endsWith('/runner.wasm'))
    if (!rel) throw new Error('hash_mix runner.wasm not found')
    const runnerBytes = readFileSync(join(genDir, rel))
    const mod = new WebAssembly.Module(runnerBytes)
    let wasmInst = null
    const instSamples = []
    for (let i = 0; i < 7; i++) {
      const ti = performance.now()
      wasmInst = new WebAssembly.Instance(mod, {})
      if (i >= 2) instSamples.push(performance.now() - ti)
    }
    const wasmSamples = []
    let wasmChecksum = null
    for (let s = 0; s < opts.sets; s++) {
      for (let i = 0; i < opts.warmup + opts.iters; i++) {
        const ti = performance.now()
        wasmChecksum = wasmInst.exports.f(N)
        const dt = performance.now() - ti
        if (i >= opts.warmup) wasmSamples.push(dt)
      }
    }

    // JS bundle (unminified so CPU profiles keep readable names)
    const hostDir = join(genDir, 'rt_host')
    mkdirSync(hostDir, { recursive: true })
    writeFileSync(
      join(hostDir, 'moon.pkg'),
      'import { "test/hashmix/rt" }\noptions("supported-targets": ["js"], link: { "js": { "exports": ["new_rt:new_rt"], "format": "esm" } })\n',
    )
    writeFileSync(hostDir + '/host.mbt', 'pub fn new_rt() -> @rt.Runtime { @rt.Runtime::new(@rt.Host::stub()) }\n')
    const h0 = performance.now()
    run('moon', ['build', '--target', 'js', '--release', 'rt_host'], genDir)
    const rt_host_build_ms = performance.now() - h0
    const s0 = performance.now()
    const split = run('moon', ['run', '--target', 'native', 'tools/build_split_js', '--', genDir, distDir, '--bundle', '--no-minify'])
    const split_build_ms = performance.now() - s0
    const hostRel = readdirSync(genDir, { recursive: true }).map(String).find((p) => p.endsWith('/rt_host.js'))
    if (!hostRel) throw new Error('rt_host.js not found')
    writeFileSync(join(genDir, 'rt_host.mjs'), readFileSync(join(genDir, hostRel)))
    const jsSize = dirSize(distDir)
    const indexSrc = readFileSync(join(distDir, 'index.mjs'), 'utf8')
    const jsTokens = {
      BigInt: (indexSrc.match(/\bBigInt\b/g) ?? []).length,
      BigInt_asUintN: (indexSrc.match(/BigInt\.asUintN\(/g) ?? []).length,
      Math_imul: (indexSrc.match(/Math\.imul\(/g) ?? []).length,
    }
    const jsRun = spawnSync(
      process.execPath,
      [join(root, 'tools/phase20/hash_mix_js_run.mjs'), genDir, distDir, String(N), String(opts.warmup), String(opts.sets * opts.iters)],
      { cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 },
    )
    if (jsRun.status !== 0) throw new Error(`hash_mix JS run failed: ${jsRun.stderr}`)
    const jsResult = JSON.parse(jsRun.stdout.trim().split('\n').pop())

    const rec = {
      config: cfg.name,
      args: cfg.args,
      transpile_ms,
      transpile_stdout_tail: tr.stdout.trim().split('\n').slice(-3),
      cli_applied: applied,
      mbt_bytes: mbt.raw,
      mbt_gzip_bytes: mbt.gz,
      mbt_files: mbt.count,
      wasm_runner: {
        build_ms: wasm_build_ms,
        bytes: runnerBytes.length,
        gzip_bytes: gzipSync(runnerBytes, { level: 9 }).length,
        instantiate_ms_median: summarize(instSamples).median,
        checksum: wasmChecksum,
        checksum_matches_original: wasmChecksum === oracle,
        stats: summarize(wasmSamples),
      },
      js_bundle: {
        rt_host_build_ms,
        split_build_ms,
        bytes: jsSize.raw,
        gzip_bytes: jsSize.gz,
        files: jsSize.count,
        load_ms: jsResult.load_ms,
        checksum: jsResult.checksum,
        checksum_matches_original: jsResult.checksum === oracle,
        stats: jsResult.stats,
        process_max_rss_kb: jsResult.process_max_rss_kb,
        tokens: jsTokens,
        split_stdout_tail: split.stdout.trim().split('\n').slice(-2),
      },
    }

    if (opts.profile) {
      const profDir = join(outDir, 'profiles')
      mkdirSync(profDir, { recursive: true })
      const profName = `hash_mix_${cfg.name}.cpuprofile`
      const p = spawnSync(
        process.execPath,
        [
          '--cpu-prof',
          `--cpu-prof-dir=${profDir}`,
          `--cpu-prof-name=${profName}`,
          join(root, 'tools/phase20/hash_mix_js_run.mjs'),
          genDir,
          distDir,
          String(N),
          '2',
          '6',
        ],
        { cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024 },
      )
      if (p.status !== 0) throw new Error(`profile run failed: ${p.stderr}`)
      const profile = JSON.parse(readFileSync(join(profDir, profName), 'utf8'))
      const agg = aggregateProfile(profile)
      writeFileSync(join(profDir, `hash_mix_${cfg.name}.summary.json`), JSON.stringify(agg, null, 2))
      rec.profile = { file: `profiles/${profName}`, total_us: agg.total_us, categories: agg.categories, top_functions: agg.functions.slice(0, 15) }
    }
    configResults.push(rec)
    console.log(
      `[hash_mix] ${cfg.name}: transpile=${transpile_ms.toFixed(1)}ms mbt=${mbt.raw} wasm_med=${rec.wasm_runner.stats.median?.toFixed(2)}ms js_med=${jsResult.stats.median?.toFixed(2)}ms checksum=${wasmChecksum}`,
    )
  }
  result.hash_mix = {
    n: N,
    original_wasm: { sha256: sha256Hex(origBytes), bytes: origBytes.length, checksum: oracle },
    wat: { path: 'tools/phase20/hash_mix.wat', sha256: sha256File(join(root, 'tools/phase20/hash_mix.wat')), compiled_with: compiled.tool },
    cli_build_ms: cliBuild.ms,
    configs: configResults,
  }
}

if (!opts.skipPerfCompare) {
  const jsonPath = join(outDir, 'perf_compare.json')
  const tsvPath = join(outDir, 'perf_compare.tsv')
  const pc = run('node', [
    'tools/perf_compare/run.mjs',
    '--no-baseline',
    '--suite',
    'all',
    '--target',
    'both',
    '--js-modes',
    'bundle',
    '--sets',
    String(opts.sets),
    '--warmup',
    '15',
    '--iters',
    '30',
    '--out',
    jsonPath,
    '--tsv',
    tsvPath,
  ])
  writeFileSync(join(outDir, 'perf_compare.log'), pc.stdout + pc.stderr)
  const report = JSON.parse(readFileSync(jsonPath, 'utf8'))
  result.perf_compare = {
    command: 'node tools/perf_compare/run.mjs --no-baseline --suite all --target both --js-modes bundle --sets ' + opts.sets + ' --warmup 15 --iters 30',
    wall_ms: pc.ms,
    json: 'perf_compare.json',
    tsv: 'perf_compare.tsv',
    env: report.env,
    records: report.records,
  }
  console.log(`[perf_compare] ${report.records.length} records, wall=${pc.ms.toFixed(0)}ms`)
}

result.env.loadavg_end = loadavg()
writeFileSync(join(outDir, 'synthetic_results.json'), JSON.stringify(result, null, 2) + '\n')
console.log(`[phase20] wrote ${join(outDir, 'synthetic_results.json')}`)
