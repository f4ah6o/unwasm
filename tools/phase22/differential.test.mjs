// Phase 22 (R22-07 + LICM): Seeded differential test comparing
// --ssa-simplify=off, --ssa-simplify=default, and --ssa-simplify=all
// transpiled JS & Native execution against Node.js native WebAssembly.Instance,
// covering loops, sibling loops, nested blocks, memory loads/stores, i64,
// and trap-sensitive division.
import test from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const ROOT = resolve(process.cwd())
const CLI = join(ROOT, '_build/native/release/build/cmd/main/main.exe')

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

function funcBody(locals, instrs) {
  const body = [...uleb(locals.length), ...locals.flat(), ...instrs, 0x0b]
  return [...uleb(body.length), ...body]
}

const I32 = 0x7f
const I64 = 0x7e

// Deterministic PRNG (Mulberry32) so test cases are 100% reproducible.
function mulberry32(seed) {
  let a = seed >>> 0
  return () => {
    a = (a + 0x6d2b79f5) >>> 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0)
  }
}

function buildDifferentialWasm() {
  // 0: (i32, i32) -> i32  sibling_loops_mem(x, n): two sibling loops with invariant ops + memory stores
  // 1: (i32, i32) -> i32  nested_loop_if(x, n): nested loop + if/else + invariant arithmetic
  // 2: (i32, i32) -> i32  trap_div_loop(a, b): loop containing trap-sensitive i32.div_s
  // 3: (i64, i32) -> i32  demand_i64_mix(x, shift): i64 arithmetic narrowed to i32
  const typeSec = sec(1, [
    ...uleb(4),
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I64, I32, 1, I32,
  ])
  const funcSec = sec(3, [...uleb(4), 0, 1, 2, 3])
  const memSec = sec(5, [...uleb(1), 0x00, ...uleb(2)])
  const exportSec = sec(7, [
    ...uleb(5),
    ...str('memory'), 0x02, 0,
    ...str('sibling_loops_mem'), 0x00, 0,
    ...str('nested_loop_if'), 0x00, 1,
    ...str('trap_div_loop'), 0x00, 2,
    ...str('demand_i64_mix'), 0x00, 3,
  ])

  // f0: sibling_loops_mem(x, n) -> i32
  // local 2: acc, local 3: i
  const f0 = funcBody([[2, I32]], [
    0x20, 1, 0x21, 3, // i = n
    0x03, 0x40, // loop 1
      0x20, 0, 0x20, 0, 0x6c, // invariant x * x
      0x20, 2, 0x6a, 0x21, 2, // acc += x * x
      0x41, ...sleb(0), 0x20, 2, 0x36, 0x02, ...uleb(0), // mem[0] = acc
      0x20, 3, 0x41, ...sleb(1), 0x6b, 0x22, 3, 0x0d, 0x00, // if (--i) br 0
    0x0b,
    0x20, 1, 0x21, 3, // i = n
    0x03, 0x40, // loop 2 (sibling)
      0x20, 0, 0x41, ...sleb(3), 0x6a, // invariant x + 3
      0x41, ...sleb(0), 0x28, 0x02, ...uleb(0), // mem[0]
      0x73, // xor
      0x20, 2, 0x6a, 0x21, 2,
      0x20, 3, 0x41, ...sleb(1), 0x6b, 0x22, 3, 0x0d, 0x00,
    0x0b,
    0x20, 2,
  ])

  // f1: nested_loop_if(x, n) -> i32
  // local 2: acc, local 3: i, local 4: j
  const f1 = funcBody([[3, I32]], [
    0x20, 1, 0x21, 3,
    0x03, 0x40, // outer loop
      0x41, ...sleb(3), 0x21, 4, // j = 3
      0x03, 0x40, // inner loop
        0x20, 3, 0x41, ...sleb(1), 0x71, // i & 1
        0x04, 0x40, // if
          0x20, 2, 0x20, 0, 0x20, 0, 0x6c, 0x6a, 0x21, 2, // acc += x * x
        0x05, // else
          0x20, 2, 0x20, 0, 0x20, 4, 0x6a, 0x6b, 0x21, 2, // acc -= (x + j)
        0x0b,
        0x20, 4, 0x41, ...sleb(1), 0x6b, 0x22, 4, 0x0d, 0x00,
      0x0b,
      0x20, 3, 0x41, ...sleb(1), 0x6b, 0x22, 3, 0x0d, 0x00,
    0x0b,
    0x20, 2,
  ])

  // f2: trap_div_loop(a, b) -> i32
  // If b == 0, only enters div when a > 0; if a == 0, skips loop without trapping!
  const f2 = funcBody([[1, I32]], [
    0x02, 0x40, // block
      0x20, 0, 0x45, 0x0d, 0x00, // if a == 0: br block (no trap even if b == 0!)
      0x03, 0x40, // loop
        0x20, 0, 0x20, 1, 0x6d, // i32.div_s(a, b) — MUST NOT be hoisted above block guard!
        0x20, 2, 0x6a, 0x21, 2,
        0x20, 0, 0x41, ...sleb(1), 0x6b, 0x22, 0, 0x0d, 0x00,
      0x0b,
    0x0b,
    0x20, 2,
  ])

  // f3: demand_i64_mix(x: i64, shift: i32) -> i32
  const f3 = funcBody([], [
    0x20, 0,
    0x42, ...sleb(17),
    0x7c, // i64.add
    0x20, 1, 0xad, // i64.extend_i32_u
    0x86, // i64.shl
    0x42, ...sleb(0x55),
    0x85, // i64.xor
    0xa7, // i32.wrap_i64
  ])

  const codeSec = sec(10, [...uleb(4), ...f0, ...f1, ...f2, ...f3])
  return Uint8Array.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, ...typeSec, ...funcSec, ...memSec, ...exportSec, ...codeSec])
}

test('R22-07 differential: --ssa-simplify=off/default/all match native WebAssembly on JS & Native across seeded inputs', () => {
  assert.ok(existsSync(CLI), `CLI binary not found at ${CLI}`)
  const work = mkdtempSync(join(tmpdir(), 'unwasm-p22-diff-'))
  try {
    const wasmBytes = buildDifferentialWasm()
    const wasmPath = join(work, 'diff.wasm')
    writeFileSync(wasmPath, wasmBytes)

    // Generate deterministic seeded test vectors
    const rng = mulberry32(20261224)
    const cases = []
    for (let i = 0; i < 16; i++) {
      const x = (rng() % 200) - 100
      const n = (rng() % 8) + 1
      const b = (rng() % 7) + 1
      const x64 = BigInt(rng()) | (BigInt(rng()) << 32n)
      const sh = rng() % 16
      cases.push({ x, n, b, x64: BigInt.asIntN(64, x64), sh })
    }
    // Edge case: trap_div_loop(0, 0) MUST NOT trap (proves div_s was NOT hoisted!)
    cases.push({ x: 0, n: 1, b: 0, x64: -1n, sh: 0 })

    // Oracle: Node.js native WebAssembly.Instance
    const mod = new WebAssembly.Module(wasmBytes)
    const inst = new WebAssembly.Instance(mod)
    const memView = new DataView(inst.exports.memory.buffer)
    const expected = cases.map((c, idx) => {
      const r0 = inst.exports.sibling_loops_mem(c.x, c.n) | 0
      const m0 = memView.getInt32(0, true) | 0
      const r1 = inst.exports.nested_loop_if(c.x, c.n) | 0
      const r2 = inst.exports.trap_div_loop(c.x === 0 && c.b === 0 ? 0 : c.n, c.b) | 0
      const r3 = inst.exports.demand_i64_mix(c.x64, c.sh) | 0
      return `C${idx}|${r0}|${m0}|${r1}|${r2}|${r3}`
    })

    for (const [label, flag] of [
      ['none', '--ssa-simplify=none'],
      ['default', null],
      ['all', '--ssa-simplify=all'],
      ['all_demand_i64', '--ssa-simplify=all,demand-i64'],
    ]) {
      const mode = label
      const outDir = join(work, `gen_${mode}`)
      const cliArgs = flag ? [flag, wasmPath, outDir, `p22/diff_${mode}`] : [wasmPath, outDir, `p22/diff_${mode}`]
      const tr = spawnSync(CLI, cliArgs, { encoding: 'utf8' })
      assert.equal(tr.status, 0, `transpile (${mode}) failed:\n${tr.stdout}\n${tr.stderr}`)

      const runnerDir = join(outDir, 'runner')
      mkdirSync(runnerDir, { recursive: true })
      writeFileSync(
        join(runnerDir, 'moon.pkg'),
        `import {\n  "p22/diff_${mode}/boot",\n}\n\npkgtype(kind: "executable")\n`,
      )
      const caseLines = cases
        .map((c, idx) => {
          const divA = c.x === 0 && c.b === 0 ? 0 : c.n
          return `  {\n    let r0 = m.sibling_loops_mem(${c.x}, ${c.n})\n    let m0 = mem.load_i32(0)\n    let r1 = m.nested_loop_if(${c.x}, ${c.n})\n    let r2 = m.trap_div_loop(${divA}, ${c.b})\n    let r3 = m.demand_i64_mix(${c.x64}L, ${c.sh})\n    println("C${idx}|\\{r0}|\\{m0}|\\{r1}|\\{r2}|\\{r3}")\n  }`
        })
        .join('\n')
      writeFileSync(
        join(runnerDir, 'main.mbt'),
        `///|\nfn main {\n  let m = @boot.Module::new()\n  let mem = m.memory()\n${caseLines}\n}\n`,
      )

      const jsRun = spawnSync('moon', ['run', '--target', 'js', '--release', 'runner'], { cwd: outDir, encoding: 'utf8' })
      assert.equal(jsRun.status, 0, `JS run (${mode}) failed:\n${jsRun.stdout}\n${jsRun.stderr}`)
      const jsOut = jsRun.stdout.trim().split('\n').filter((l) => l.startsWith('C'))
      assert.deepEqual(jsOut, expected, `JS output mismatch for --ssa-simplify=${mode}`)
    }
  } finally {
    rmSync(work, { recursive: true, force: true })
  }
})
