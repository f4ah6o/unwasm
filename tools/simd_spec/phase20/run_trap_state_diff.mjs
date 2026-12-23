// Differential check of trap-time memory semantics on the generated JS package.
//
// spec_runner executes each `assert_trap` in a separate test and skips it in the
// stateful returns test, so it cannot observe memory *after* a trap. This
// harness runs the raw Wasm on Node/V8 and the unwasm-generated JS package
// action-by-action (catching trap exceptions) and compares results and traps.
//
// Usage: node tools/simd_spec/phase20/run_trap_state_diff.mjs
import { execFileSync, spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const HERE = dirname(fileURLToPath(import.meta.url))
const ROOT = resolve(HERE, '../../..')
const actions = JSON.parse(readFileSync(join(HERE, 'trap_state_actions.json'), 'utf8'))
const work = join(ROOT, '.local/phase20-c/trap_state')
rmSync(work, { recursive: true, force: true })
mkdirSync(work, { recursive: true })

const wasmPath = join(work, 'mem.wasm')
const watText = readFileSync(join(HERE, 'phase20_memory.wast'), 'utf8')
const modEnd = watText.indexOf('\n)\n')
if (modEnd < 0) throw new Error('module terminator not found')
const watPath = join(work, 'mem.wat')
writeFileSync(watPath, watText.slice(0, modEnd + 3))
const wr = spawnSync('wat2wasm', [watPath, '-o', wasmPath], { encoding: 'utf8' })
if (wr.status !== 0) throw new Error(`wat2wasm failed: ${wr.stderr}`)

// --- V8 oracle: run actions sequentially on the raw Wasm module ---
const oracle = []
{
  const inst = new WebAssembly.Instance(new WebAssembly.Module(readFileSync(wasmPath)))
  for (const a of actions) {
    try {
      const r = inst.exports[a.name](...a.args)
      oracle.push({ ok: true, v: typeof r === 'bigint' ? r.toString() : r === undefined ? null : r })
    } catch (e) {
      oracle.push({ ok: false })
    }
  }
}

// --- Generate and build the JS package ---
const genDir = join(work, 'gen')
execFileSync('moon', ['run', '--target', 'native', 'cmd/main', '--', wasmPath, genDir, 'test/p20mem'], {
  cwd: ROOT, stdio: ['ignore', 'pipe', 'inherit'], encoding: 'utf8',
})
const runnerDir = join(genDir, 'runner_js')
mkdirSync(runnerDir, { recursive: true })
const exportsList = JSON.stringify(actions.map((_, i) => `a${i}:a${i}`))
writeFileSync(
  join(runnerDir, 'moon.pkg'),
  `import { "test/p20mem/boot" }\noptions("supported-targets": ["js"], link: { "js": { "exports": ${exportsList}, "format": "esm" } })\n`,
)
const lines = ['let m : @boot.Module = @boot.Module::new()']
const VOID = new Set(['write_at', 'write_v128_at', 'store_v128_at_65520', 'store_v128_at_65521'])
actions.forEach((a, i) => {
  const args = a.args.join(', ')
  lines.push(VOID.has(a.name)
    ? `pub fn a${i}() -> Int64 { m.${a.name}(${args}); 0L }`
    : `pub fn a${i}() -> Int64 { m.${a.name}(${args}).to_int64() }`)
})
writeFileSync(join(runnerDir, 'run.mbt'), lines.join('\n') + '\n')
execFileSync('moon', ['build', '--target', 'js', '--release', 'runner_js'], {
  cwd: genDir, stdio: ['ignore', 'pipe', 'inherit'],
})
const rel = readdirSync(genDir, { recursive: true }).map(String).find((p) => p.endsWith('/runner_js.js'))
if (!rel) throw new Error('runner_js.js not found')
const mjs = join(work, 'runner_js.mjs')
writeFileSync(mjs, readFileSync(join(genDir, rel)))
const mod = await import(pathToFileURL(mjs).href)

let failures = 0
for (let i = 0; i < actions.length; i++) {
  const a = actions[i]
  let got
  try {
    got = { ok: true, v: mod[`a${i}`]().toString() }
  } catch (e) {
    got = { ok: false }
  }
  const want = oracle[i]
  const same = got.ok === want.ok && (!got.ok || want.v === null || String(got.v) === String(want.v))
  if (!same) {
    failures++
    console.log(`FAIL #${i} ${a.name}(${a.args.join(',')}): oracle=${JSON.stringify(want)} generated=${JSON.stringify(got)}`)
  }
}
console.log(`trap-state differential: ${actions.length - failures}/${actions.length} actions match V8`)
process.exit(failures === 0 ? 0 : 1)
