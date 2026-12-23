#!/usr/bin/env node
// Phase 20 trap-safe SROA differential harness.
//
// Compares, for every generated case invocation:
//   * original Wasm executed by V8 (Node WebAssembly)  -- the oracle
//   * BASE compiler (git BASE_SHA build, or --base-cli)
//   * candidate compiler (current worktree build, or --candidate-cli)
// on: return value, trap presence, trap kind (normalized), full observable
// memory (length + FNV-1a hash, observed even after a trap), mutable globals,
// and imported host function side effects (call count + argument sum).
//
// Usage:
//   node tools/phase20_sroa/harness.mjs --cases 10000 --seed 20261223
//   node tools/phase20_sroa/harness.mjs --cases 128 --candidate-cli <exe> \
//        --candidate-args "--ssa-simplify=all,alias-mem" --shrink 0
import { execFileSync, spawn } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { cpus } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { generateCase, renderModule } from './generator.mjs'
import { shrinkFailure } from './shrink.mjs'

export const BASE_SHA = '3a6ad82bd97108cebaa1b2e99df7f8ed7414fb09'
const HERE = dirnameOrDot()
function dirnameOrDot() {
  try {
    return dirname(fileURLToPath(import.meta.url))
  } catch {
    return '.'
  }
}
const REPO = resolve(HERE, '../..')

export function parseArgs(argv) {
  const opts = {
    seed: 20261223,
    cases: 10000,
    batchSize: 128,
    inputs: 3,
    jobs: Math.max(1, Math.min(8, cpus().length - 1)),
    outDir: join(REPO, '.local/phase20_sroa/run'),
    workDir: null,
    wat2wasm: process.env.WAT2WASM || '/opt/homebrew/bin/wat2wasm',
    moon: process.env.MOON || 'moon',
    baseCli: null,
    baseArgs: '',
    candidateCli: null,
    candidateArgs: '',
    baseRev: BASE_SHA,
    maxFailures: 20,
    shrink: true,
    maxShrinkFailures: 1,
    maxShrinkTrials: 200,
    keepWork: false,
    report: null,
    help: false,
  }
  const intArg = (v, flag) => {
    if (!/^\d+$/.test(v)) throw new Error(`${flag} requires a non-negative integer, got ${JSON.stringify(v)}`)
    return Number(v)
  }
  for (let i = 0; i < argv.length; i++) {
    let a = argv[i]
    let inline = null
    if (a.startsWith('--') && a.includes('=')) {
      inline = a.slice(a.indexOf('=') + 1)
      a = a.slice(0, a.indexOf('='))
    }
    const need = () => {
      if (inline !== null) return inline
      if (i + 1 >= argv.length) throw new Error(`${a} requires a value`)
      return argv[++i]
    }
    switch (a) {
      case '--seed': opts.seed = intArg(need(), a) >>> 0; break
      case '--cases': opts.cases = intArg(need(), a); break
      case '--batch-size': opts.batchSize = intArg(need(), a); break
      case '--inputs': opts.inputs = intArg(need(), a); break
      case '--jobs': opts.jobs = Math.max(1, intArg(need(), a)); break
      case '--out-dir': opts.outDir = resolve(need()); break
      case '--work-dir': opts.workDir = resolve(need()); break
      case '--wat2wasm': opts.wat2wasm = need(); break
      case '--moon': opts.moon = need(); break
      case '--base-cli': opts.baseCli = resolve(need()); break
      case '--base-args': opts.baseArgs = need(); break
      case '--candidate-cli': opts.candidateCli = resolve(need()); break
      case '--candidate-args': opts.candidateArgs = need(); break
      case '--base-rev': opts.baseRev = need(); break
      case '--max-failures': opts.maxFailures = intArg(need(), a); break
      case '--shrink': {
        const v = need()
        opts.shrink = v !== '0' && v !== 'false'
        break
      }
      case '--max-shrink-failures': opts.maxShrinkFailures = intArg(need(), a); break
      case '--max-shrink-trials': opts.maxShrinkTrials = intArg(need(), a); break
      case '--keep-work': opts.keepWork = true; break
      case '--report': opts.report = resolve(need()); break
      case '--help': case '-h': opts.help = true; break
      default: throw new Error(`Unknown argument: ${a}`)
    }
  }
  if (opts.batchSize <= 0) throw new Error('--batch-size must be positive')
  if (opts.cases <= 0) throw new Error('--cases must be positive')
  if (!opts.workDir) opts.workDir = join(opts.outDir, 'work')
  if (!opts.report) opts.report = join(opts.outDir, 'report.json')
  return opts
}

function splitArgs(s) {
  return String(s || '').split(/\s+/).filter(Boolean)
}

function ensureBaseCli(opts) {
  if (opts.baseCli) {
    if (!existsSync(opts.baseCli)) throw new Error(`--base-cli not found: ${opts.baseCli}`)
    return opts.baseCli
  }
  const cacheName = opts.baseRev === BASE_SHA ? 'base-src' : `base-src-${String(opts.baseRev).slice(0, 12)}`
  const cached = join(REPO, '.local/phase20-d', cacheName, '_build/native/release/build/cmd/main/main.exe')
  if (existsSync(cached)) return cached
  const src = join(REPO, '.local/phase20-d', cacheName)
  process.stderr.write(`[harness] preparing BASE ${opts.baseRev} source at ${src}\n`)
  mkdirSync(src, { recursive: true })
  execFileSync('bash', ['-c', `git archive ${opts.baseRev} | tar -x -C '${src}'`], { cwd: REPO, stdio: 'inherit' })
  execFileSync(opts.moon, ['build', '--target', 'native', '--release', 'cmd/main'], { cwd: src, stdio: 'inherit' })
  if (!existsSync(cached)) throw new Error('failed to build BASE CLI')
  return cached
}

function ensureCandidateCli(opts) {
  if (opts.candidateCli) {
    if (!existsSync(opts.candidateCli)) throw new Error(`--candidate-cli not found: ${opts.candidateCli}`)
    return opts.candidateCli
  }
  const exe = join(REPO, '_build/native/release/build/cmd/main/main.exe')
  if (!existsSync(exe)) {
    process.stderr.write('[harness] building candidate CLI in current worktree\n')
    execFileSync(opts.moon, ['build', '--target', 'native', '--release', 'cmd/main'], { cwd: REPO, stdio: 'inherit' })
  }
  if (!existsSync(exe)) throw new Error('failed to build candidate CLI')
  return exe
}

function runWorker(jobPath) {
  return new Promise((resolvePromise) => {
    const child = spawn(process.execPath, [join(HERE, 'worker.mjs'), '--job', jobPath], { stdio: ['ignore', 'pipe', 'pipe'] })
    let out = ''
    let err = ''
    child.stdout.on('data', (d) => (out += d))
    child.stderr.on('data', (d) => (err += d))
    child.on('close', (code) => {
      let parsed = null
      try {
        parsed = JSON.parse(out)
      } catch (e) {
        parsed = { workerError: `invalid worker output (code ${code}): ${out.slice(0, 500)} ${err.slice(0, 2000)}` }
      }
      if (err) parsed.workerStderr = err.slice(0, 2000)
      resolvePromise(parsed)
    })
  })
}

function sumCounters(dst, src) {
  if (!src) return
  for (const [k, v] of Object.entries(src)) dst[k] = (dst[k] || 0) + v
}

async function main() {
  const opts = parseArgs(process.argv.slice(2))
  if (opts.help) {
    process.stdout.write(
      [
        'Phase 20 trap-safe SROA differential harness',
        '  --seed <u32> --cases <n> --batch-size <n> --inputs <n> --jobs <n>',
        '  --out-dir <dir> --work-dir <dir> --report <path> --keep-work',
        '  --wat2wasm <path> --moon <path>',
        '  --base-cli <exe> --base-args "<args>" --base-rev <sha>',
        '  --candidate-cli <exe> --candidate-args "<args>"',
        '  --max-failures <n> --shrink <0|1> --max-shrink-failures <n> --max-shrink-trials <n>',
        '',
      ].join('\n'),
    )
    return
  }
  const baseCli = ensureBaseCli(opts)
  const candidateCli = ensureCandidateCli(opts)
  mkdirSync(opts.outDir, { recursive: true })
  mkdirSync(opts.workDir, { recursive: true })
  const jobsDir = join(opts.workDir, 'jobs')
  mkdirSync(jobsDir, { recursive: true })
  const batches = Math.ceil(opts.cases / opts.batchSize)
  const report = {
    tool: 'tools/phase20_sroa/harness.mjs',
    startedAt: new Date().toISOString(),
    config: {
      seed: opts.seed,
      cases: opts.cases,
      batchSize: opts.batchSize,
      inputsPerCase: opts.inputs,
      jobs: opts.jobs,
      base: { rev: opts.baseRev, cli: baseCli, args: splitArgs(opts.baseArgs) },
      candidate: { cli: candidateCli, args: splitArgs(opts.candidateArgs) },
      wat2wasm: opts.wat2wasm,
      moon: opts.moon,
      node: process.version,
      platform: process.platform,
      arch: process.arch,
    },
    totals: {
      batches,
      cases: 0,
      executions: {},
      failures: 0,
      compileErrors: 0,
      byBackend: {},
    },
    applied: { base: {}, cand: {} },
    rejected: { base: {}, cand: {} },
    failures: [],
    compileErrors: [],
    shrink: [],
    batchSummaries: [],
  }
  const backends = {
    base: { cli: baseCli, args: splitArgs(opts.baseArgs) },
    cand: { cli: candidateCli, args: splitArgs(opts.candidateArgs) },
  }
  for (let b = 0; b < batches; b++) {
    writeFileSync(
      join(jobsDir, `batch-${b}.json`),
      JSON.stringify({
        seed: opts.seed,
        batchIndex: b,
        batchSize: opts.batchSize,
        totalCases: opts.cases,
        inputsPerCase: opts.inputs,
        workDir: opts.workDir,
        wat2wasm: opts.wat2wasm,
        moon: opts.moon,
        maxFailures: opts.maxFailures,
        backends,
      }),
    )
  }
  let next = 0
  let done = 0
  const started = Date.now()
  async function pump() {
    while (true) {
      const b = next++
      if (b >= batches) return
      const res = await runWorker(join(jobsDir, `batch-${b}.json`))
      done += 1
      if (res.workerError) {
        report.totals.compileErrors += 1
        report.compileErrors.push({ batch: b, stage: 'worker', message: res.workerError })
      } else {
        report.totals.cases += res.cases || 0
        for (const [k, v] of Object.entries(res.executions || {})) report.totals.executions[k] = (report.totals.executions[k] || 0) + v
        for (const f of res.failures || []) {
          report.totals.failures += 1
          report.totals.byBackend[f.backend] = (report.totals.byBackend[f.backend] || 0) + 1
          report.failures.push(f)
        }
        for (const ce of res.compileErrors || []) {
          report.totals.compileErrors += 1
          report.compileErrors.push({ batch: b, ...ce })
        }
        for (const name of ['base', 'cand']) {
          sumCountersFor(report.applied[name], res.applied?.[name])
          sumCounters(report.rejected[name], res.rejected?.[name])
        }
        report.batchSummaries.push({ batch: b, cases: res.cases, executions: res.executions, failures: (res.failures || []).length })
      }
      if (done % Math.max(1, Math.floor(batches / 20)) === 0 || done === batches) {
        const secs = ((Date.now() - started) / 1000).toFixed(1)
        process.stderr.write(
          `[harness] ${done}/${batches} batches, cases=${report.totals.cases}, failures=${report.totals.failures}, compileErrors=${report.totals.compileErrors}, ${secs}s\n`,
        )
      }
    }
  }
  function sumCountersFor(dst, src) {
    if (!src) return
    for (const [k, v] of Object.entries(src)) dst[k] = (dst[k] || 0) + v
  }
  await Promise.all(Array.from({ length: Math.min(opts.jobs, batches) }, () => pump()))
  report.finishedAt = new Date().toISOString()
  report.durationMs = Date.now() - started

  // ---- Failure preservation and reduction.
  if (report.failures.length > 0) {
    const failuresDir = join(opts.outDir, 'failures')
    mkdirSync(failuresDir, { recursive: true })
    let shrunk = 0
    for (const f of report.failures) {
      const dir = join(failuresDir, `case-${f.caseId}-${f.backend}`)
      if (existsSync(dir)) continue
      mkdirSync(dir, { recursive: true })
      const c = generateCase(opts.seed, f.caseId)
      const wat = renderModule({ cases: [c], globals: c.globals, data: c.data })
      writeFileSync(join(dir, 'case.wat'), wat)
      writeFileSync(
        join(dir, 'meta.json'),
        JSON.stringify(
          {
            masterSeed: opts.seed,
            caseId: f.caseId,
            perCaseSeed: f.seed,
            backend: f.backend,
            backendConfig: backends[f.backend],
            args: f.args,
            inputIndex: f.inputIndex,
            diffs: f.diffs,
            expected: f.expected,
            got: f.got,
            regenerate: `node tools/phase20_sroa/harness.mjs --seed ${opts.seed} --cases ${f.caseId + 1} --batch-size ${f.caseId + 1}`,
          },
          null,
          2,
        ) + '\n',
      )
      if (opts.shrink && shrunk < opts.maxShrinkFailures && f.diffs.length > 0) {
        shrunk += 1
        process.stderr.write(`[harness] shrinking case ${f.caseId} (${f.backend}) ...\n`)
        try {
          const sh = await shrinkFailure({
            masterSeed: opts.seed,
            caseId: f.caseId,
            args: f.args,
            backend: backends[f.backend],
            workDir: join(opts.workDir, 'shrink'),
            wat2wasm: opts.wat2wasm,
            moon: opts.moon,
            maxTrials: opts.maxShrinkTrials,
            log: (m) => process.stderr.write(m + '\n'),
          })
          writeFileSync(join(dir, 'minimized.wat'), sh.wat || '')
          writeFileSync(
            join(dir, 'minimized-meta.json'),
            JSON.stringify(
              {
                shrunk: sh.shrunk,
                trials: sh.trials,
                accepted: sh.accepted,
                diffs: sh.diffs,
                expected: sh.expected,
                got: sh.got,
                reason: sh.reason,
                history: sh.history || [],
              },
              null,
              2,
            ) + '\n',
          )
          try {
            execFileSync(opts.wat2wasm, [join(dir, 'minimized.wat'), '-o', join(dir, 'minimized.wasm')], { stdio: 'ignore' })
          } catch {}
          report.shrink.push({ caseId: f.caseId, backend: f.backend, shrunk: sh.shrunk, trials: sh.trials, accepted: sh.accepted, diffs: sh.diffs })
        } catch (e) {
          report.shrink.push({ caseId: f.caseId, backend: f.backend, error: String(e && e.message ? e.message : e) })
        }
      }
    }
  }
  writeFileSync(opts.report, JSON.stringify(report, null, 2) + '\n')
  process.stderr.write(
    `[harness] DONE cases=${report.totals.cases} executions=${JSON.stringify(report.totals.executions)} failures=${report.totals.failures} compileErrors=${report.totals.compileErrors} report=${opts.report}\n`,
  )
  if (process.env.PHASE20_SROA_QUIET !== '1') {
    process.stdout.write(
      JSON.stringify(
        {
          cases: report.totals.cases,
          executions: report.totals.executions,
          failures: report.totals.failures,
          compileErrors: report.totals.compileErrors,
          byBackend: report.totals.byBackend,
          report: opts.report,
        },
        null,
        2,
      ) + '\n',
    )
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch((e) => {
    process.stderr.write(String(e && e.stack ? e.stack : e) + '\n')
    process.exitCode = 1
  })
}
