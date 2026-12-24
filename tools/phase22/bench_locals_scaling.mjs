// Phase 22 (R22-02): Reproducible Baseline vs Candidate transpile scaling
// benchmark for N = 1000, 2000, 4000, 8000, 16000 mutable locals, separating
// cold vs warm runs and recording host telemetry.
import { spawnSync } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { performance } from 'node:perf_hooks'
import { summarize } from '../phase20/lib.mjs'
import { collectSystemTelemetry } from '../phase20/manifest.mjs'

function uleb(n) {
  const out = []
  let v = n >>> 0
  do {
    let b = v & 0x7f
    v >>>= 7
    if (v !== 0) b |= 0x80
    out.push(b)
  } while (v !== 0)
  return out
}

function sleb(n) {
  const out = []
  let v = n | 0
  for (;;) {
    const b = v & 0x7f
    v >>= 7
    if ((v === 0 && (b & 0x40) === 0) || (v === -1 && (b & 0x40) !== 0)) {
      out.push(b)
      return out
    }
    out.push(b | 0x80)
  }
}

function sec(id, body) {
  return [id, ...uleb(body.length), ...body]
}

function str(s) {
  const b = Buffer.from(s, 'utf8')
  return [...uleb(b.length), ...b]
}

function buildMutableLocalsWasm(n) {
  const I32 = 0x7f
  const typeSec = sec(1, [...uleb(1), 0x60, 0, 1, I32])
  const funcSec = sec(3, [...uleb(1), 0])
  const exportSec = sec(7, [...uleb(1), ...str('run'), 0x00, 0])

  const instrs = [0x41, ...sleb(0)]
  for (let i = 0; i < n; i++) {
    instrs.push(0x41, ...sleb(i), 0x21, ...uleb(i)) // i32.const i; local.set i
    instrs.push(0x20, ...uleb(i), 0x6a)             // local.get i; i32.add
  }
  const body = [...uleb(1), ...uleb(n), I32, ...instrs, 0x0b]
  const codeSec = sec(10, [...uleb(1), ...uleb(body.length), ...body])
  return Uint8Array.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, ...typeSec, ...funcSec, ...exportSec, ...codeSec])
}

const baseCli = process.argv[2]
const candCli = process.argv[3]
const sizes = [1000, 2000, 4000, 8000, 16000]
const warmIters = 3

const work = mkdtempSync(join(tmpdir(), 'unwasm-p22-scale-'))
const preTel = collectSystemTelemetry(work)
const rows = []

try {
  for (const n of sizes) {
    const wasmPath = join(work, `locals_${n}.wasm`)
    writeFileSync(wasmPath, buildMutableLocalsWasm(n))

    const runOne = (cli, tag) => {
      const outDir = join(work, `out_${tag}_${n}`)
      const measure = () => {
        rmSync(outDir, { recursive: true, force: true })
        const t0 = performance.now()
        const r = spawnSync(cli, [wasmPath, outDir, `bench/l${n}`], { encoding: 'utf8' })
        const dt = performance.now() - t0
        if (r.status !== 0) throw new Error(`${tag} N=${n} failed: ${r.stderr}`)
        return dt
      }
      const coldMs = measure()
      const warmSamples = []
      for (let i = 0; i < warmIters; i++) warmSamples.push(measure())
      rmSync(outDir, { recursive: true, force: true })
      return { cold_ms: coldMs, warm: summarize(warmSamples) }
    }

    const base = runOne(baseCli, 'base')
    const cand = runOne(candCli, 'cand')
    rows.push({
      n,
      base_cold_ms: Number(base.cold_ms.toFixed(2)),
      base_warm_median_ms: Number(base.warm.median.toFixed(2)),
      cand_cold_ms: Number(cand.cold_ms.toFixed(2)),
      cand_warm_median_ms: Number(cand.warm.median.toFixed(2)),
      speedup_warm: Number((base.warm.median / cand.warm.median).toFixed(2)),
    })
  }
} finally {
  rmSync(work, { recursive: true, force: true })
}

const postTel = collectSystemTelemetry(tmpdir())
console.log(JSON.stringify({ telemetry_pre: preTel, telemetry_post: postTel, rows }, null, 2))
