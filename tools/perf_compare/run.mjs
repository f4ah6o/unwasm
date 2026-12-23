// Reproducible benchmark harness for unwasm (Phase 16).
// Usage:
//   node tools/perf_compare/run.mjs [baseline_rev] [options]
// Options:
//   --baseline <rev>       Baseline git revision (default: HEAD)
//   --no-baseline          Skip baseline comparison (measure original vs current only)
//   --suite <name>         core4 | simd | all (default: core4)
//   --target <name>        wasm | js | both (default: wasm)
//   --js-modes <csv>       Comma-separated JS modes: bundle,split,lazy (default: bundle,split,lazy)
//   --sets <n>             Number of rotated measurement sets (default: 3)
//   --warmup <n>           Warmup iterations per set (default: 15)
//   --iters <n>            Measured iterations per set (default: 30)
//   --out <path>           Write full JSON report to path
//   --tsv <path>           Write summary TSV to path
//   --extra <arg>          Extra transpiler argument (repeatable)
//   --label <name>         Configuration label recorded in the report
import { execFileSync } from 'node:child_process'
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, readdirSync, rmSync, statSync } from 'node:fs'
import { tmpdir, cpus, loadavg, platform, arch } from 'node:os'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { gzipSync } from 'node:zlib'
import { getWorkloads } from './workloads.mjs'
import { inspectGeneratedDir, parseCliStats, sha256Hex } from './gen_stats.mjs'

const MAX_BUF = 128 * 1024 * 1024

function run(cwd, cmd, args, input) {
  try {
    return execFileSync(cmd, args, {
      cwd,
      input,
      maxBuffer: MAX_BUF,
      stdio: ['pipe', 'pipe', 'inherit'],
    })
  } catch (e) {
    // Surface the child's captured stdout (e.g. the CLI's "unknown option"
    // diagnostic) before rethrowing; Node's default error printout does not
    // include it, which would hide why transpilation failed.
    if (e.stdout) process.stderr.write(e.stdout)
    if (e.stderr) process.stderr.write(e.stderr)
    throw e
  }
}

function parseArgs(argv) {
  const opts = {
    baselineRev: null,
    noBaseline: false,
    suite: 'core4',
    target: 'wasm',
    jsModes: ['moon', 'bundle', 'split', 'lazy'],
    sets: 3,
    warmup: 15,
    iters: 30,
    out: null,
    tsv: null,
    extra: [],
    label: null,
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--no-baseline') opts.noBaseline = true
    else if (a === '--baseline') opts.baselineRev = argv[++i]
    else if (a === '--suite') opts.suite = argv[++i]
    else if (a === '--target') opts.target = argv[++i]
    else if (a === '--js-modes') opts.jsModes = argv[++i].split(',').filter(Boolean)
    else if (a === '--sets') opts.sets = Number(argv[++i])
    else if (a === '--warmup') opts.warmup = Number(argv[++i])
    else if (a === '--iters') opts.iters = Number(argv[++i])
    else if (a === '--out') opts.out = argv[++i]
    else if (a === '--tsv') opts.tsv = argv[++i]
    else if (a === '--extra') opts.extra.push(argv[++i])
    else if (a === '--label') opts.label = argv[++i]
    else if (!a.startsWith('-') && opts.baselineRev === null) opts.baselineRev = a
    else throw new Error(`Unknown argument: ${a}`)
  }
  if (!opts.noBaseline && opts.baselineRev === null) opts.baselineRev = 'HEAD'
  return opts
}

function walkFiles(dir, pred) {
  const out = []
  function rec(d) {
    for (const ent of readdirSync(d, { withFileTypes: true })) {
      const full = join(d, ent.name)
      if (ent.isDirectory()) {
        if (ent.name === '_build' || ent.name === 'target' || ent.name === '.git') continue
        rec(full)
      } else if (!pred || pred(full)) {
        out.push(full)
      }
    }
  }
  rec(dir)
  return out
}

function sumFileSizes(files) {
  let raw = 0
  let gz = 0
  for (const f of files) {
    const buf = readFileSync(f)
    raw += buf.length
    gz += gzipSync(buf, { level: 9 }).length
  }
  return { raw, gz, count: files.length }
}

function stats(samples) {
  const a = [...samples].sort((x, y) => x - y)
  const n = a.length
  const pct = (p) => {
    const idx = (n - 1) * p
    const lo = Math.floor(idx)
    const hi = Math.ceil(idx)
    return lo === hi ? a[lo] : a[lo] + (a[hi] - a[lo]) * (idx - lo)
  }
  const med = pct(0.5)
  const p25 = pct(0.25)
  const p75 = pct(0.75)
  const p95 = pct(0.95)
  return {
    n,
    median: med,
    min: a[0],
    max: a[n - 1],
    p25,
    p75,
    p95,
    iqr: p75 - p25,
  }
}

function transpile(root, input, out, extraArgs = [], extra = []) {
  // Always generate into a clean directory: never reuse a previous run's files.
  rmSync(out, { recursive: true, force: true })
  const t0 = performance.now()
  const stdout = run(root, 'moon', ['run', 'cmd/main', '--target', 'native', '--', input, out, 'test/perf', ...extraArgs, ...extra]).toString('utf8')
  const transpile_ms = performance.now() - t0
  const mbtFiles = walkFiles(out, (p) => p.endsWith('.mbt'))
  const mbt = sumFileSizes(mbtFiles)
  return {
    transpile_ms,
    mbt_bytes: mbt.raw,
    mbt_gzip_bytes: mbt.gz,
    mbt_files: mbt.count,
    ...inspectGeneratedDir(out),
    cli: parseCliStats(stdout),
  }
}

function buildWasmCandidate(root, input, out, extra = []) {
  const gen = transpile(root, input, out, [], extra)
  mkdirSync(join(out, 'runner'))
  writeFileSync(
    join(out, 'runner', 'moon.pkg'),
    'import { "test/perf/boot" }\noptions(link: { "wasm": { "exports": ["f:f"] } })\n',
  )
  writeFileSync(
    join(out, 'runner', 'run.mbt'),
    'let m : @boot.Module = @boot.Module::new()\npub fn f(n : Int) -> Int { m.f(n) }\n',
  )
  const t0 = performance.now()
  run(out, 'moon', ['build', '--target', 'wasm', '--release', 'runner'])
  const build_ms = performance.now() - t0
  const rel = readdirSync(out, { recursive: true }).find((p) => String(p).endsWith('/runner.wasm'))
  if (!rel) throw new Error(`runner.wasm not found under ${out}`)
  const wasmBytes = readFileSync(join(out, String(rel)))
  return {
    bytes: wasmBytes.length,
    gzip_bytes: gzipSync(wasmBytes, { level: 9 }).length,
    wasm_sha256: sha256Hex(wasmBytes),
    wasmBytes,
    ...gen,
    build_ms,
  }
}

function prepareWasmInstance(bytes) {
  const mod = new WebAssembly.Module(bytes)
  const start = []
  let f
  for (let i = 0; i < 35; i++) {
    const t = performance.now()
    f = new WebAssembly.Instance(mod, {}).exports.f
    if (i >= 5) start.push(performance.now() - t)
  }
  return { instantiate_ms: stats(start).median, f }
}

async function buildAndLoadJsCandidate(root, genDir, distDir, mode) {
  if (mode === 'moon') {
    const runnerDir = join(genDir, 'runner_js')
    mkdirSync(runnerDir, { recursive: true })
    writeFileSync(
      join(runnerDir, 'moon.pkg'),
      'import { "test/perf/boot" }\noptions("supported-targets": ["js"], link: { "js": { "exports": ["f:f"], "format": "esm" } })\n',
    )
    writeFileSync(
      join(runnerDir, 'run.mbt'),
      'let m : @boot.Module = @boot.Module::new()\npub fn f(n : Int) -> Int { m.f(n) }\n',
    )
    const t0 = performance.now()
    run(genDir, 'moon', ['build', '--target', 'js', '--release', 'runner_js'])
    const build_ms = performance.now() - t0
    const rel = readdirSync(genDir, { recursive: true }).find((p) => String(p).endsWith('/runner_js.js'))
    if (!rel) throw new Error(`runner_js.js not found under ${genDir}`)
    const jsPath = join(genDir, String(rel))
    const mjsPath = join(distDir, 'runner_js.mjs')
    mkdirSync(distDir, { recursive: true })
    const rawBuf = readFileSync(jsPath)
    writeFileSync(mjsPath, rawBuf)
    const tLoad = performance.now()
    const mod = await import(pathToFileURL(mjsPath).href)
    const instantiate_ms = performance.now() - tLoad
    return {
      mode,
      bytes: rawBuf.length,
      gzip_bytes: gzipSync(rawBuf, { level: 9 }).length,
      artifact_sha256: sha256Hex(rawBuf),
      js_files: 1,
      build_ms,
      instantiate_ms,
      f: (arg) => mod.f(arg),
    }
  }

  // Ensure a tiny rt_host ESM module exists to construct @rt.Runtime
  const hostDir = join(genDir, 'rt_host')
  const hostMjs = join(genDir, 'rt_host.mjs')
  if (!readdirSync(genDir).includes('rt_host.mjs')) {
    mkdirSync(hostDir, { recursive: true })
    writeFileSync(
      join(hostDir, 'moon.pkg'),
      'import { "test/perf/rt" }\noptions("supported-targets": ["js"], link: { "js": { "exports": ["new_rt:new_rt"], "format": "esm" } })\n',
    )
    writeFileSync(
      join(hostDir, 'host.mbt'),
      'pub fn new_rt() -> @rt.Runtime { @rt.Runtime::new(@rt.Host::stub()) }\n',
    )
    run(genDir, 'moon', ['build', '--target', 'js', '--release', 'rt_host'])
    const rel = readdirSync(genDir, { recursive: true }).find((p) => String(p).endsWith('/rt_host.js'))
    if (!rel) throw new Error(`rt_host.js not found under ${genDir}`)
    writeFileSync(hostMjs, readFileSync(join(genDir, String(rel))))
  }

  const flags = mode === 'split' ? [] : [`--${mode}`]
  const t0 = performance.now()
  run(root, 'moon', ['run', '--target', 'native', 'tools/build_split_js', '--', genDir, distDir, ...flags])
  const build_ms = performance.now() - t0
  const jsFiles = walkFiles(distDir, (p) => p.endsWith('.mjs') || p.endsWith('.js'))
  const sizes = sumFileSizes(jsFiles)
  const artifact_sha256 = sha256Hex(
    Buffer.from(
      [...jsFiles]
        .sort()
        .map((f) => `${f.slice(distDir.length + 1)}\0${sha256Hex(readFileSync(f))}\n`)
        .join(''),
      'utf8',
    ),
  )

  const tLoad = performance.now()
  const hostMod = await import(pathToFileURL(hostMjs).href)
  const rt = hostMod.new_rt()
  const loader = await import(pathToFileURL(join(distDir, 'index.mjs')).href)
  await loader.registerAll(rt)
  const fn0 = rt.fn_sig_0[0]
  if (typeof fn0 !== 'function') {
    throw new Error(`JS mode=${mode} failed to register fn_sig_0[0]`)
  }
  const instantiate_ms = performance.now() - tLoad
  return {
    mode,
    bytes: sizes.raw,
    gzip_bytes: sizes.gz,
    artifact_sha256,
    js_files: sizes.count,
    build_ms,
    instantiate_ms,
    f: (arg) => fn0(rt, arg),
  }
}

function invokeBench(fn, workload, iter) {
  const loops = workload.benchLoops ?? 1
  const arg = workload.benchArg(iter)
  let v = 0
  for (let k = 0; k < loops; k++) v = fn(arg)
  return v
}

function verifyCorrectness(workload, candidates) {
  const orig = candidates[0]
  for (const arg of workload.verifyArgs) {
    const expected = orig.f(arg)
    for (let i = 1; i < candidates.length; i++) {
      const actual = candidates[i].f(arg)
      if (actual !== expected) {
        throw new Error(
          `Correctness mismatch on ${workload.name}(${arg}): ${candidates[i].label} returned ${actual}, expected ${expected}`,
        )
      }
    }
  }
}

function runTimedSets(workload, candidates, { sets, warmup, iters }) {
  for (const c of candidates) c.times = []
  let lastChecksum = null
  for (let s = 0; s < sets; s++) {
    for (let i = 0; i < warmup + iters; i++) {
      const results = []
      for (let j = 0; j < candidates.length; j++) {
        const idx = (s + i + j) % candidates.length
        const c = candidates[idx]
        const t0 = performance.now()
        const v = invokeBench(c.f, workload, i)
        const dt = performance.now() - t0
        if (i >= warmup) c.times.push(dt)
        results.push({ label: c.label, v })
      }
      const unique = new Set(results.map((r) => r.v))
      if (unique.size !== 1) {
        throw new Error(
          `Runtime checksum mismatch on ${workload.name} set=${s} iter=${i}: ${JSON.stringify(results)}`,
        )
      }
      lastChecksum = results[0].v
    }
  }
  return lastChecksum
}

function formatNum(v, d = 3) {
  return typeof v === 'number' && Number.isFinite(v) ? v.toFixed(d) : '-'
}

async function main() {
  const opts = parseArgs(process.argv.slice(2))
  const tmp = mkdtempSync(join(tmpdir(), 'perf-'))
  const baseDir = join(tmp, 'base')
  try {
    const headSha = run('.', 'git', ['rev-parse', 'HEAD']).toString().trim()
    const moonVer = run('.', 'moon', ['version']).toString().trim()
    let baselineSha = null
    if (!opts.noBaseline) {
      baselineSha = run('.', 'git', ['rev-parse', opts.baselineRev]).toString().trim()
      mkdirSync(baseDir)
      const tarBuf = run('.', 'git', ['archive', baselineSha])
      run(baseDir, 'tar', ['-x'], tarBuf)
    }

    const env = {
      timestamp_utc: new Date().toISOString(),
      node: process.version,
      v8: process.versions.v8,
      moon: moonVer,
      platform: platform(),
      arch: arch(),
      cpu_model: cpus()[0]?.model ?? 'unknown',
      cpu_count: cpus().length,
      loadavg_start: loadavg(),
      head_sha: headSha,
      baseline_sha: baselineSha,
      config_label: opts.label,
      extra_args: opts.extra,
      options: opts,
    }

    console.log(
      `[perf_compare] node=${env.node} v8=${env.v8} moon="${env.moon}" head=${headSha.slice(0, 8)} base=${baselineSha ? baselineSha.slice(0, 8) : 'none'} suite=${opts.suite} target=${opts.target}`,
    )

    const workloads = getWorkloads(opts.suite)
    const records = []

    for (const w of workloads) {
      const inputPath = join(tmp, `${w.name}.wasm`)
      writeFileSync(inputPath, w.bytes)

      // ---- Wasm target comparison ----
      if (opts.target === 'wasm' || opts.target === 'both') {
        const origPrep = prepareWasmInstance(w.bytes)
        const candidates = [
          {
            label: 'original',
            target: 'wasm',
            bytes: w.bytes.length,
            gzip_bytes: gzipSync(w.bytes, { level: 9 }).length,
            ...origPrep,
          },
        ]
        if (baselineSha) {
          const b = buildWasmCandidate(baseDir, inputPath, join(tmp, `${w.name}_base_wasm`))
          const bp = prepareWasmInstance(b.wasmBytes)
          candidates.push({ label: 'baseline', target: 'wasm', ...b, ...bp, wasmBytes: undefined })
        }
        const cur = buildWasmCandidate('.', inputPath, join(tmp, `${w.name}_cur_wasm`), opts.extra)
        const cp = prepareWasmInstance(cur.wasmBytes)
        candidates.push({ label: 'current', target: 'wasm', ...cur, ...cp, wasmBytes: undefined })

        verifyCorrectness(w, candidates)
        const checksum = runTimedSets(w, candidates, opts)

        const origMed = stats(candidates[0].times).median
        const baseCand = candidates.find((c) => c.label === 'baseline')
        const baseMed = baseCand ? stats(baseCand.times).median : null

        for (const c of candidates) {
          const st = stats(c.times)
          const rec = {
            workload: w.name,
            suite: w.suite,
            sha256: w.sha256,
            target: 'wasm',
            label: c.label,
            config_label: opts.label,
            extra_args: opts.extra,
            checksum,
            bytes: c.bytes,
            gzip_bytes: c.gzip_bytes,
            wasm_sha256: c.wasm_sha256 ?? (c.label === 'original' ? w.sha256 : null),
            artifact_sha256: c.artifact_sha256 ?? c.wasm_sha256 ?? (c.label === 'original' ? w.sha256 : null),
            mbt_bytes: c.mbt_bytes ?? null,
            mbt_gzip_bytes: c.mbt_gzip_bytes ?? null,
            mbt_files: c.mbt_files ?? null,
            gen_bytes: c.gen_bytes ?? null,
            gen_file_count: c.gen_file_count ?? null,
            gen_sha256: c.gen_sha256 ?? null,
            gen_files: c.gen_files ?? null,
            gen_functions: c.gen_functions ?? null,
            gen_chunk_functions: c.gen_chunk_functions ?? null,
            cli: c.cli ?? null,
            transpile_ms: c.transpile_ms ?? null,
            build_ms: c.build_ms ?? null,
            instantiate_ms: c.instantiate_ms,
            run_ms_median: st.median,
            run_ms_p95: st.p95,
            run_ms_min: st.min,
            run_ms_max: st.max,
            run_ms_iqr: st.iqr,
            samples: st.n,
            ratio_vs_original: st.median / origMed,
            ratio_vs_baseline: baseMed ? st.median / baseMed : null,
          }
          records.push(rec)
          console.log(
            `${w.name} [wasm:${c.label}] bytes=${rec.bytes}(gz=${rec.gzip_bytes}) init=${formatNum(rec.instantiate_ms)}ms med=${formatNum(rec.run_ms_median)}ms p95=${formatNum(rec.run_ms_p95)}ms vs_orig=${formatNum(rec.ratio_vs_original)}x` +
              (rec.ratio_vs_baseline ? ` vs_base=${formatNum(rec.ratio_vs_baseline)}x` : ''),
          )
        }
      }

      // ---- JS target comparison (original Wasm on V8 vs unwasm JS bundle/split/lazy) ----
      if (opts.target === 'js' || opts.target === 'both') {
        const origPrep = prepareWasmInstance(w.bytes)
        const candidates = [
          {
            label: 'original_wasm',
            target: 'js',
            bytes: w.bytes.length,
            gzip_bytes: gzipSync(w.bytes, { level: 9 }).length,
            ...origPrep,
          },
        ]
        const jsGenDir = join(tmp, `${w.name}_cur_js_gen`)
        const gen = transpile('.', inputPath, jsGenDir, [], opts.extra)
        for (const mode of opts.jsModes) {
          const distDir = join(tmp, `${w.name}_cur_js_${mode}`)
          const built = await buildAndLoadJsCandidate('.', jsGenDir, distDir, mode)
          candidates.push({
            label: `js_${mode}`,
            target: 'js',
            ...gen,
            ...built,
          })
        }

        verifyCorrectness(w, candidates)
        const checksum = runTimedSets(w, candidates, opts)
        const origMed = stats(candidates[0].times).median

        for (const c of candidates) {
          const st = stats(c.times)
          const rec = {
            workload: w.name,
            suite: w.suite,
            sha256: w.sha256,
            target: 'js',
            label: c.label,
            config_label: opts.label,
            extra_args: opts.extra,
            checksum,
            bytes: c.bytes,
            gzip_bytes: c.gzip_bytes,
            wasm_sha256: null,
            artifact_sha256: c.artifact_sha256 ?? (c.label === 'original_wasm' ? w.sha256 : null),
            mbt_bytes: c.mbt_bytes ?? null,
            mbt_gzip_bytes: c.mbt_gzip_bytes ?? null,
            mbt_files: c.mbt_files ?? null,
            gen_bytes: c.gen_bytes ?? null,
            gen_file_count: c.gen_file_count ?? null,
            gen_sha256: c.gen_sha256 ?? null,
            gen_files: c.gen_files ?? null,
            gen_functions: c.gen_functions ?? null,
            gen_chunk_functions: c.gen_chunk_functions ?? null,
            cli: c.cli ?? null,
            transpile_ms: c.transpile_ms ?? null,
            build_ms: c.build_ms ?? null,
            instantiate_ms: c.instantiate_ms,
            run_ms_median: st.median,
            run_ms_p95: st.p95,
            run_ms_min: st.min,
            run_ms_max: st.max,
            run_ms_iqr: st.iqr,
            samples: st.n,
            ratio_vs_original: st.median / origMed,
            ratio_vs_baseline: null,
          }
          records.push(rec)
          console.log(
            `${w.name} [js:${c.label}] bytes=${rec.bytes}(gz=${rec.gzip_bytes}) init=${formatNum(rec.instantiate_ms)}ms med=${formatNum(rec.run_ms_median)}ms p95=${formatNum(rec.run_ms_p95)}ms vs_orig=${formatNum(rec.ratio_vs_original)}x`,
          )
        }
      }
    }

    env.loadavg_end = loadavg()
    if (opts.out) {
      const outPath = resolve(opts.out)
      writeFileSync(outPath, JSON.stringify({ env, records }, null, 2) + '\n')
      console.log(`[perf_compare] wrote JSON report: ${outPath}`)
    }
    if (opts.tsv) {
      const tsvPath = resolve(opts.tsv)
      const cols = [
        'workload',
        'suite',
        'target',
        'label',
        'bytes',
        'gzip_bytes',
        'transpile_ms',
        'build_ms',
        'instantiate_ms',
        'run_ms_median',
        'run_ms_p95',
        'run_ms_iqr',
        'samples',
        'ratio_vs_original',
        'ratio_vs_baseline',
        'checksum',
        'sha256',
      ]
      const lines = [cols.join('\t')]
      for (const r of records) {
        lines.push(cols.map((k) => (r[k] === null || r[k] === undefined ? '' : String(r[k]))).join('\t'))
      }
      writeFileSync(tsvPath, lines.join('\n') + '\n')
      console.log(`[perf_compare] wrote TSV summary: ${tsvPath}`)
    }
  } finally {
    if (tmp.startsWith(join(tmpdir(), 'perf-'))) {
      rmSync(tmp, { recursive: true, force: true })
    }
  }
}

await main()
