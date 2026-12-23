// Micro-benchmark for v128.const operands inside SIMD loops.
// Usage: node tools/simd_spec/phase20/bench_const.mjs --label before --out out.json
import { execFileSync, spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const ROOT = resolve(HERE, '../../..')
const args = process.argv.slice(2)
let label = 'run'
let outPath = null
for (let i = 0; i < args.length; i++) {
  if (args[i] === '--label') label = args[++i]
  else if (args[i] === '--out') outPath = args[++i]
  else throw new Error('unknown arg ' + args[i])
}
const work = join(ROOT, '.local/phase20-c/perf/const_bench', label)
rmSync(work, { recursive: true, force: true })
mkdirSync(work, { recursive: true })

const wasmPath = join(work, 'const_kernel.wasm')
const wr = spawnSync('wat2wasm', [join(HERE, 'const_kernel.wat'), '-o', wasmPath], { encoding: 'utf8' })
if (wr.status !== 0) throw new Error('wat2wasm failed: ' + wr.stderr)

// --- transpile + build generated wasm runner ---
const genDir = join(work, 'gen')
execFileSync('moon', ['run', '--target', 'native', 'cmd/main', '--', wasmPath, genDir, 'test/p20micro'], {
  cwd: ROOT, stdio: ['ignore', 'ignore', 'inherit'],
})
const runMbts = [
  'let m : @boot.Module = @boot.Module::new()',
  'pub fn setup() -> Int { m.fill(); 0 }',
  'pub fn run() -> Int { m.run() }',
].join('\n') + '\n'
const wasmRunner = join(genDir, 'runner')
mkdirSync(wasmRunner, { recursive: true })
writeFileSync(join(wasmRunner, 'moon.pkg'),
  'import { "test/p20micro/boot" }\noptions(link: { "wasm": { "exports": ["setup:setup", "run:run"] } })\n')
writeFileSync(join(wasmRunner, 'run.mbt'), runMbts)
execFileSync('moon', ['build', '--target', 'wasm', '--release', 'runner'], { cwd: genDir, stdio: ['ignore', 'ignore', 'inherit'] })
const wasmRel = readdirSync(genDir, { recursive: true }).map(String).find((p) => p.endsWith('/runner.wasm'))
if (!wasmRel) throw new Error('runner.wasm not found')
const genWasm = join(work, 'gen_runner.wasm')
writeFileSync(genWasm, readFileSync(join(genDir, wasmRel)))

// --- build generated JS bundle ---
const jsRunner = join(genDir, 'runner_js')
mkdirSync(jsRunner, { recursive: true })
writeFileSync(join(jsRunner, 'moon.pkg'),
  'import { "test/p20micro/boot" }\noptions("supported-targets": ["js"], link: { "js": { "exports": ["setup:setup", "run:run"], "format": "esm" } })\n')
writeFileSync(join(jsRunner, 'run.mbt'), runMbts)
execFileSync('moon', ['build', '--target', 'js', '--release', 'runner_js'], { cwd: genDir, stdio: ['ignore', 'ignore', 'inherit'] })
const jsRel = readdirSync(genDir, { recursive: true }).map(String).find((p) => p.endsWith('/runner_js.js'))
if (!jsRel) throw new Error('runner_js.js not found')
const genJs = join(work, 'gen_runner.mjs')
writeFileSync(genJs, readFileSync(join(genDir, jsRel)))

// --- static counts ---
const scalarPath = join(genDir, 'chunk_000/funcs_scalar.mbt')
const scalar = readFileSync(scalarPath, 'utf8')
const jsText = readFileSync(genJs, 'utf8')
const stats = {
  scalar_mbt_bytes: Buffer.byteLength(scalar),
  simd_calls_in_scalar: (scalar.match(/@simd\./g) || []).length,
  reinterpret_from_int_in_scalar: (scalar.match(/Float::reinterpret_from_int/g) || []).length,
  wasm_bytes: readFileSync(genWasm).length,
  js_bytes: Buffer.byteLength(jsText),
  js_BigInt_tokens: (jsText.match(/BigInt/g) || []).length,
}

// --- timing child ---
const timeChild = join(work, 'time_child.mjs')
writeFileSync(timeChild, `
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'
const [kind, artifact, warmupS, samplesS] = process.argv.slice(2)
let setup, run
if (kind === 'js') {
  const mod = await import(pathToFileURL(artifact).href)
  setup = mod.setup; run = mod.run
} else {
  const inst = new WebAssembly.Instance(new WebAssembly.Module(readFileSync(artifact)))
  if (kind === 'orig') { setup = () => inst.exports.fill(); run = () => inst.exports.run() }
  else { setup = inst.exports.setup; run = inst.exports.run }
}
setup()
const checksum = run()
setup()
// calibrate reps so one sample is roughly 10 ms
let reps = 1
for (;;) {
  const t0 = performance.now()
  for (let i = 0; i < reps; i++) run()
  const dt = performance.now() - t0
  if (dt > 10 || reps > 1e7) break
  reps = Math.max(reps + 1, Math.ceil(reps * 12 / Math.max(dt, 0.01)))
}
const warmup = Number(warmupS)
const samples = Number(samplesS)
for (let i = 0; i < warmup; i++) run()
const vals = []
for (let i = 0; i < samples; i++) {
  const t0 = performance.now()
  for (let r = 0; r < reps; r++) run()
  vals.push((performance.now() - t0) / reps)
}
const sorted = [...vals].sort((a, b) => a - b)
const pct = (p) => sorted[Math.min(sorted.length - 1, Math.floor(p * (sorted.length - 1)))]
console.log(JSON.stringify({ median: pct(0.5), p25: pct(0.25), p75: pct(0.75), reps, checksum: String(checksum) }))
`)

function runChild(kind, artifact) {
  const r = spawnSync('node', [timeChild, kind, artifact, '15', '30'], { encoding: 'utf8' })
  if (r.status !== 0) throw new Error(`time child failed: ${r.stderr}`)
  return JSON.parse(r.stdout.trim())
}

const impls = [
  ['orig_wasm', 'orig', wasmPath],
  ['gen_wasm', 'wasm', genWasm],
  ['gen_js', 'js', genJs],
]
const sets = 3
const results = {}
for (const [name, kind, artifact] of impls) results[name] = { sets: [] }
for (let setIdx = 0; setIdx < sets; setIdx++) {
  for (const [name, kind, artifact] of impls) {
    results[name].sets.push(runChild(kind, artifact))
  }
}
const summary = { label, stats, impls: {} }
for (const [name] of impls) {
  const setsData = results[name].sets
  const meds = setsData.map((s) => s.median).sort((a, b) => a - b)
  const checksums = [...new Set(setsData.map((s) => s.checksum))]
  summary.impls[name] = {
    median_ms: meds[1],
    set_medians_ms: meds,
    p25_ms: setsData.map((s) => s.p25),
    p75_ms: setsData.map((s) => s.p75),
    reps: setsData.map((s) => s.reps),
    checksums,
  }
}
if (outPath) writeFileSync(outPath, JSON.stringify(summary, null, 2) + '\n')
console.log(JSON.stringify(summary, null, 2))
