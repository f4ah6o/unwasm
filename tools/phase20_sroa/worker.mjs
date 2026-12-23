// Per-batch worker for the Phase 20 differential harness.
// Generates one batch module, transpiles it with every configured backend,
// builds each generated JS runner, and compares every case invocation against
// the original Wasm executed by V8.
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { generateBatch, renderModule, GLOBAL_COUNT } from './generator.mjs'
import { writeRunner } from './runner.mjs'
import { diffObservations, runCandidate, runOracle, summarizeObservation } from './observe.mjs'

const MAX_BUF = 128 * 1024 * 1024

function run(cwd, cmd, args, input) {
  try {
    return execFileSync(cmd, args, { cwd, input, maxBuffer: MAX_BUF, stdio: ['pipe', 'pipe', 'pipe'] })
  } catch (e) {
    const msg = [
      `command failed: ${cmd} ${args.join(' ')}`,
      e.stdout ? e.stdout.toString('utf8') : '',
      e.stderr ? e.stderr.toString('utf8') : '',
    ].join('\n')
    const err = new Error(msg)
    err.stdout = e.stdout ? e.stdout.toString('utf8') : ''
    err.stderr = e.stderr ? e.stderr.toString('utf8') : ''
    throw err
  }
}

function parseCliStats(stdout) {
  const text = String(stdout ?? '')
  const applied = [...text.matchAll(/\bssa_simplify=\[([^\]]*)\]/g)].at(-1)
  const rejected = [...text.matchAll(/\bssa_rejected=\[([^\]]*)\]/g)].at(-1)
  const parse = (m) => {
    if (!m) return null
    const out = {}
    for (const part of m[1].split(',')) {
      const mm = /^([^=]+)=(\d+)$/.exec(part.trim())
      if (mm) out[mm[1].trim()] = Number(mm[2])
    }
    return out
  }
  return { applied: parse(applied), rejected: parse(rejected) }
}

function findRunnerJs(dir) {
  for (const rel of readdirSync(dir, { recursive: true })) {
    const s = String(rel)
    if (s.endsWith('/runner_js.js') || s === 'runner_js.js') return join(dir, s)
  }
  return null
}

function readJob() {
  const i = process.argv.indexOf('--job')
  if (i < 0 || i + 1 >= process.argv.length) throw new Error('missing --job <file>')
  return JSON.parse(readFileSync(process.argv[i + 1], 'utf8'))
}

async function main() {
  const job = readJob()
  const { seed, batchIndex, batchSize, totalCases, inputsPerCase, workDir, wat2wasm, moon } = job
  const batch = generateBatch(seed, batchIndex, batchSize, totalCases)
  const count = batch.cases.length
  const result = {
    batchIndex,
    cases: count,
    executions: {},
    failures: [],
    compileErrors: [],
    applied: {},
    rejected: {},
  }
  if (count === 0) {
    process.stdout.write(JSON.stringify(result))
    return
  }
  const batchDir = join(workDir, `batch-${batchIndex}`)
  rmSync(batchDir, { recursive: true, force: true })
  mkdirSync(batchDir, { recursive: true })
  const watPath = join(batchDir, 'batch.wat')
  const wasmPath = join(batchDir, 'batch.wasm')
  writeFileSync(watPath, renderModule(batch))
  run(batchDir, wat2wasm, [watPath, '-o', wasmPath])

  // ---- Oracle: original Wasm compiled once, fresh instance per invocation.
  let compiled
  try {
    compiled = new WebAssembly.Module(readFileSync(wasmPath))
  } catch (e) {
    result.compileErrors.push({ stage: 'oracle_module', message: String(e && e.message ? e.message : e) })
    process.stdout.write(JSON.stringify(result))
    return
  }

  // ---- Backends: transpile + build runner JS.
  const backends = {}
  for (const [name, cfg] of Object.entries(job.backends)) {
    const outDir = join(batchDir, name)
    const modName = `p20b${batchIndex}${name}`
    const backend = { name, runner: null, error: null }
    try {
      const stdout = run(batchDir, cfg.cli, [wasmPath, outDir, modName, ...(cfg.args || [])]).toString('utf8')
      const stats = parseCliStats(stdout)
      result.applied[name] = stats.applied
      result.rejected[name] = stats.rejected
      writeRunner(outDir, modName, count)
      run(outDir, moon, ['build', '--target', 'js', '--release', 'runner_js'])
      const jsPath = findRunnerJs(outDir)
      if (!jsPath) throw new Error('runner_js.js not found under ' + outDir)
      backend.runner = await import(pathToFileURL(jsPath).href + `?b=${batchIndex}&n=${name}&t=${Date.now()}`)
    } catch (e) {
      backend.error = String(e && e.message ? e.message : e)
      result.compileErrors.push({ stage: name, message: backend.error.slice(0, 4000) })
    }
    backends[name] = backend
  }

  // ---- Differential execution.
  const backendNames = Object.keys(job.backends)
  for (const n of backendNames) result.executions[n] = 0
  result.executions.oracle = 0
  const failureCap = job.maxFailures ?? 50
  for (let i = 0; i < count; i++) {
    const c = batch.cases[i]
    const exportName = 'f' + i
    const inputs = c.inputs.slice(0, inputsPerCase)
    for (let k = 0; k < inputs.length; k++) {
      const args = inputs[k]
      const expected = runOracle(compiled, exportName, args)
      result.executions.oracle += 1
      for (const name of backendNames) {
        const backend = backends[name]
        if (!backend.runner) continue
        const got = runCandidate(backend.runner, i, args)
        result.executions[name] += 1
        const diffs = diffObservations(expected, got)
        if (diffs.length > 0 && result.failures.length < failureCap) {
          result.failures.push({
            backend: name,
            caseId: c.caseId,
            seed: c.seed,
            batchIndex,
            localIndex: i,
            exportName,
            inputIndex: k,
            args,
            diffs,
            expected: summarizeObservation(expected),
            got: summarizeObservation(got),
          })
        }
      }
    }
  }
  process.stdout.write(JSON.stringify(result))
}

main().catch((e) => {
  process.stderr.write(String(e && e.stack ? e.stack : e) + '\n')
  process.stdout.write(JSON.stringify({ workerError: String(e && e.message ? e.message : e) }))
  process.exitCode = 1
})
