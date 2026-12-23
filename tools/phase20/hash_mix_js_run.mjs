// Child process used for timing/profiling the JS bundle of hash_mix.
// Usage: node [--cpu-prof ...] hash_mix_js_run.mjs <gen-dir> <dist-dir> <n> <warmup> <iters>
import { writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { performance } from 'node:perf_hooks'
import { summarize } from './lib.mjs'

const [genArg, distArg, nArg, warmupArg, itersArg, outArg] = process.argv.slice(2)
const genDir = resolve(genArg)
const distDir = resolve(distArg)
const n = Number(nArg)
const warmup = Number(warmupArg)
const iters = Number(itersArg)

const tLoad0 = performance.now()
const hostMod = await import(pathToFileURL(join(genDir, 'rt_host.mjs')).href)
const rt = hostMod.new_rt()
const loader = await import(pathToFileURL(join(distDir, 'index.mjs')).href)
await loader.registerAll(rt)
const load_ms = performance.now() - tLoad0
const fn0 = rt.fn_sig_0[0]
if (typeof fn0 !== 'function') throw new Error('failed to register fn_sig_0[0]')

const samples = []
let checksum = null
for (let i = 0; i < warmup + iters; i++) {
  const t0 = performance.now()
  checksum = fn0(rt, n)
  const dt = performance.now() - t0
  if (i >= warmup) samples.push(dt)
}
const stats = summarize(samples)
const result = {
  load_ms,
  n,
  warmup,
  iters,
  checksum,
  stats,
  process_max_rss_kb: process.resourceUsage().maxRSS,
}
if (outArg) writeFileSync(resolve(outArg), JSON.stringify(result, null, 2))
console.log(JSON.stringify(result))
