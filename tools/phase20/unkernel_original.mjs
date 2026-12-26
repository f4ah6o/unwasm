// Reference measurements of the ORIGINAL upstream unkernel.wasm running under
// the official `unkernel` Node SDK. This is NOT unwasm-generated code: it
// establishes what the application does (boot to shell, deterministic guest
// workloads, memory load, peak RSS) and is labelled as such in the report.
//
// Usage:
//   node tools/phase20/unkernel_original.mjs <package-dir> <out.json> [--samples 3]
// `package-dir` must contain node_modules/unkernel (npm install unkernel).
import { writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { performance } from 'node:perf_hooks'
import { createHash } from 'node:crypto'
import { loadavg, cpus, platform, arch } from 'node:os'
import { summarize } from './lib.mjs'

const argv = process.argv.slice(2)
let samples = 3
const positional = []
for (let i = 0; i < argv.length; i++) {
  if (argv[i] === '--samples') samples = Number(argv[++i])
  else positional.push(argv[i])
}
const [pkgDirArg, outArg] = positional
if (!pkgDirArg || !outArg) throw new Error('usage: unkernel_original.mjs <package-dir> <out.json> [--samples N]')
const pkgDir = resolve(pkgDirArg)
const { createKernel } = await import(pathToFileURL(join(pkgDir, 'node_modules/unkernel/dist/node.mjs')).href)

const ANSI = /\u001b\[[0-9;?]*[a-zA-Z]/g
const clean = (s) => s.replace(ANSI, '').replace(/\r/g, '')

// Expected values for deterministic guest commands.
const SEQ_SHA = createHash('sha256').update(Array.from({ length: 100000 }, (_, i) => `${i + 1}\n`).join('')).digest('hex')
const ZERO64_SHA = createHash('sha256').update(Buffer.alloc(64 * 1024 * 1024, 0)).digest('hex')
const BIGINT_EXPR = 's=0; for(i=1;i<=2000;i++) s += i*6364136223846793003; s'
const BIGINT_EXPECTED = (6364136223846793003n * (2000n * 2001n / 2n)).toString()

const WORKLOADS = [
  { id: 'shell_echo', cmd: 'echo phase20-ok', expect: /phase20-ok/, kind: 'control' },
  { id: 'sha256_seq_100k', cmd: 'seq 1 100000 | sha256sum', expect: new RegExp(SEQ_SHA), kind: 'cpu/hash' },
  { id: 'bc_bigint_2000', cmd: `echo '${BIGINT_EXPR}' | bc`, expect: new RegExp(BIGINT_EXPECTED), kind: 'big-integer' },
  { id: 'dd_zero_64m_tmpfs', cmd: 'dd if=/dev/zero of=/tmp/phase20.bin bs=1M count=64 2>&1 | tail -1; sha256sum /tmp/phase20.bin', expect: new RegExp(ZERO64_SHA), kind: 'memory' },
  { id: 'free', cmd: 'free', expect: /Mem:\s+\d+/, kind: 'control' },
]

let runCounter = 0
async function runOnce() {
  const runId = runCounter++
  const t0 = performance.now()
  let out = ''
  let firstOutput = null
  const vm = await createKernel({})
  const created = performance.now()
  vm.onOutput((bytes) => {
    const s = Buffer.from(bytes).toString('utf8')
    if (firstOutput === null && s.length) firstOutput = performance.now()
    out += s
  })
  const waitFor = async (re, timeoutMs) => {
    const t = performance.now()
    while (performance.now() - t < timeoutMs) {
      if (re.test(clean(out))) return true
      await new Promise((r) => setTimeout(r, 10))
    }
    return false
  }
  const ready = await waitFor(/~ # /, 30000)
  const readyMs = performance.now() - t0
  const workloads = []
  for (const w of WORKLOADS) {
    if (!ready) break
    const sentinel = `__PHASE20_${runId}_${w.id}__`
    out = ''
    const tw = performance.now()
    vm.write(`${w.cmd}; echo ${sentinel}\n`)
    const done = await waitFor(new RegExp(`${sentinel}[\\s\\S]*${sentinel}`), 60000)
    // The first sentinel is the echoed command line, the second is its output.
    const text = clean(out)
    const idx = text.lastIndexOf(sentinel)
    const before = idx > 0 ? text.slice(0, idx) : text
    workloads.push({
      id: w.id,
      kind: w.kind,
      ms: performance.now() - tw,
      done,
      pass: w.expect.test(before),
      output_tail: before.trim().split('\n').slice(-3).join(' | ').slice(-300),
    })
  }
  const rssBeforePoweroff = process.memoryUsage().rss
  out = ''
  vm.write('poweroff\n')
  const exited = await Promise.race([vm.exited.then(() => true), new Promise((r) => setTimeout(() => r(false), 10000))])
  return {
    create_ms: created - t0,
    first_output_ms: firstOutput === null ? null : firstOutput - t0,
    shell_ready_ms: ready ? readyMs : null,
    shell_ready: ready,
    workloads,
    rss_before_poweroff_bytes: rssBeforePoweroff,
    poweroff_exited: exited,
  }
}

const runs = []
for (let i = 0; i < samples; i++) {
  runs.push(await runOnce())
  await new Promise((r) => setTimeout(r, 200))
}
const result = {
  schema: 'unwasm-phase20-unkernel-original-v1',
  note: 'ORIGINAL upstream unkernel.wasm under the official Node SDK; not unwasm-generated code',
  timestamp_utc: new Date().toISOString(),
  node: process.version,
  v8: process.versions.v8,
  platform: platform(),
  arch: arch(),
  cpu_model: cpus()[0]?.model ?? 'unknown',
  loadavg_start: loadavg(),
  sdk_package: 'unkernel@0.3.0-261211-8c60aa6',
  expected: { seq_sha256: SEQ_SHA, zero64_sha256: ZERO64_SHA, bigint_expected: BIGINT_EXPECTED },
  runs,
  summary: {
    create_ms: summarize(runs.map((r) => r.create_ms)),
    shell_ready_ms: summarize(runs.filter((r) => r.shell_ready).map((r) => r.shell_ready_ms)),
    workloads: Object.fromEntries(
      WORKLOADS.map((w) => [
        w.id,
        {
          pass_all: runs.length > 0 && runs.every((r) => r.workloads.find((x) => x.id === w.id)?.pass === true),
          ms: summarize(runs.map((r) => r.workloads.find((x) => x.id === w.id)?.ms).filter((v) => typeof v === 'number')),
        },
      ]),
    ),
  },
  process_max_rss_kb: process.resourceUsage().maxRSS,
  loadavg_end: loadavg(),
}
writeFileSync(resolve(outArg), JSON.stringify(result, null, 2) + '\n')
console.log(JSON.stringify({ shell_ready_ms: result.summary.shell_ready_ms, workloads: result.summary.workloads, max_rss_kb: result.process_max_rss_kb }))
process.exit(0)
