// Step 2 (Adaptive Loop Unrolling) differential test + boundary test harness.
//
// Usage:
//   node tools/loop_unroll/run.mjs [--keep] [--targets native,wasm,js,wasm-gc]
//
// For each of the K1-K4 SIMD workloads in tools/perf_compare/workloads.mjs:
//   1. run the original Wasm in V8 (Node WebAssembly) to obtain oracle results
//   2. transpile with the current worktree (`moon run cmd/main -- --simd native ...`)
//   3. compare `f(n)` for many lengths (including residuals 0..9) on the MoonBit
//      `wasm` target in V8, including trap equivalence
//   4. compare direct kernel calls (sum/axpy/dot/copy) on normal, last-1-byte-OOB,
//      zero-trip, and u32-wrap-boundary arguments (trap equivalence)
//   5. embed the V8 oracle values into a generated MoonBit test package and run
//      `moon test` for native / js / wasm-gc
//   6. transpile a small side-effecting loop that stores 0xCD before trapping and
//      compare the memory bytes observed after the trap between the original Wasm
//      and the generated (slow-path) loop.
//
// Exit code 0 means every executed check passed.
import { execFileSync } from 'node:child_process'
import {
  mkdtempSync,
  mkdirSync,
  writeFileSync,
  readFileSync,
  readdirSync,
  rmSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { getWorkloads } from '../perf_compare/workloads.mjs'

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '../..')
const MAX_BUF = 128 * 1024 * 1024

function run(cwd, cmd, args) {
  return execFileSync(cmd, args, {
    cwd,
    maxBuffer: MAX_BUF,
    stdio: ['ignore', 'pipe', 'pipe'],
  })
}

function parseArgs(argv) {
  const opts = { keep: false, targets: ['native', 'js', 'wasm-gc'] }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--keep') opts.keep = true
    else if (a === '--targets') opts.targets = argv[++i].split(',').filter(Boolean)
    else throw new Error(`unknown argument: ${a}`)
  }
  return opts
}

function toI32(v) {
  return v | 0
}

function findFile(dir, suffix) {
  for (const ent of readdirSync(dir, { withFileTypes: true })) {
    const p = join(dir, ent.name)
    if (ent.isDirectory()) {
      if (ent.name === 'node_modules' || ent.name === '.git') continue
      const hit = findFile(p, suffix)
      if (hit) return hit
    } else if (p.endsWith(suffix)) return p
  }
  return null
}

// ---------------------------------------------------------------------------
// Wasm oracle helpers
// ---------------------------------------------------------------------------

function instantiate(bytes) {
  const mod = new WebAssembly.Module(bytes)
  return new WebAssembly.Instance(mod, {})
}

function callFresh(bytes, fn, args) {
  const inst = instantiate(bytes)
  try {
    const v = inst.exports[fn](...args)
    return { trap: false, value: typeof v === 'number' ? toI32(v) : null }
  } catch (e) {
    if (e instanceof WebAssembly.RuntimeError) return { trap: true, error: e.message }
    throw e
  }
}

function callExisting(inst, fn, args) {
  try {
    const v = inst.exports[fn](...args)
    return { trap: false, value: typeof v === 'number' ? toI32(v) : null }
  } catch (e) {
    if (e instanceof WebAssembly.RuntimeError) return { trap: true, error: e.message }
    throw e
  }
}

function sameOutcome(a, b) {
  if (a.trap !== b.trap) return false
  if (a.trap) return true
  return a.value === b.value
}

function fmtOutcome(o) {
  return o.trap ? 'trap' : String(o.value)
}

// ---------------------------------------------------------------------------
// Generated MoonBit runner package
// ---------------------------------------------------------------------------

const KERNEL_WRAPPERS = {
  k1_i32x4_sum: `pub fn sum(p_0 : Int, p_1 : Int) -> Int { m.sum(p_0, p_1) }`,
  k2_f32x4_axpy: `pub fn axpy(p_0 : Int, p_1 : Int, p_2 : Int, p_3 : Int, p_4 : Float) -> Unit { m.axpy(p_0, p_1, p_2, p_3, p_4) }`,
  k3_i32x4_dot: `pub fn dot(p_0 : Int, p_1 : Int, p_2 : Int) -> Int { m.dot(p_0, p_1, p_2) }`,
  k4_v128_copy: `pub fn copy(p_0 : Int, p_1 : Int, p_2 : Int) -> Unit { m.copy(p_0, p_1, p_2) }`,
}

const KERNEL_EXPORTS = {
  k1_i32x4_sum: ['f', 'sum'],
  k2_f32x4_axpy: ['f', 'axpy'],
  k3_i32x4_dot: ['f', 'dot'],
  k4_v128_copy: ['f', 'copy'],
}

function writeRunner(outDir, modName, w) {
  const wasmRunner = join(outDir, 'runner_wasm')
  mkdirSync(wasmRunner, { recursive: true })
  const exportsList = KERNEL_EXPORTS[w.name]
    .map((n) => `"${n}:${n}"`)
    .join(', ')
  writeFileSync(
    join(wasmRunner, 'moon.pkg'),
    `import { "${modName}/boot" @boot }\noptions(link: { "wasm": { "exports": [${exportsList}] } })\n`,
  )
  writeFileSync(
    join(wasmRunner, 'runner.mbt'),
    [
      'let m : @boot.Module = @boot.Module::new()',
      'pub fn f(n : Int) -> Int { m.f(n) }',
      KERNEL_WRAPPERS[w.name],
      '',
    ].join('\n'),
  )
  return wasmRunner
}

function writeTestRunner(outDir, modName, w, cases) {
  const dir = join(outDir, 'runner_test')
  mkdirSync(dir, { recursive: true })
  writeFileSync(
    join(dir, 'moon.pkg'),
    `import { "${modName}/boot" @boot }\n`,
  )
  const rows = cases.map(([n, v]) => `(${n}, ${v})`).join(',\n  ')
  writeFileSync(
    join(dir, 'runner_test.mbt'),
    [
      `test "${w.name}: f(n) matches V8 oracle for residual/non-multiple lengths" {`,
      `  let cases : Array[(Int, Int)] = [`,
      `  ${rows},`,
      `  ]`,
      `  for c in cases {`,
      `    let m = @boot.Module::new()`,
      `    assert_eq(m.f(c.0), c.1)`,
      `  }`,
      `}`,
      '',
    ].join('\n'),
  )
  return dir
}

// ---------------------------------------------------------------------------
// Boundary test vectors (direct kernel calls)
// ---------------------------------------------------------------------------

const BOUNDARY_CASES = {
  k1_i32x4_sum: {
    // memory = 256 KiB (262144 bytes); sum(ptr, n) does v128 loads at ptr + (i<<2), i += 4.
    fn: 'sum',
    cases: [
      ['normal zero-trip n=0', [0, 0]],
      ['normal zero-trip n=1', [0, 1]],
      ['normal zero-trip n=3', [0, 3]],
      ['normal n=4', [0, 4]],
      ['normal n=5', [0, 5]],
      ['normal n=7', [0, 7]],
      ['normal n=8', [0, 8]],
      ['normal n=9', [0, 9]],
      ['normal n=257', [0, 257]],
      ['normal unaligned ptr=1,n=8', [1, 8]],
      ['last valid v128 ptr=262128,n=4', [262128, 4]],
      ['last 1 byte OOB ptr=262129,n=4', [262129, 4]],
      ['last 1 byte OOB ptr=262143,n=4', [262143, 4]],
      ['2nd iteration OOB ptr=262128,n=8', [262128, 8]],
      ['zero-trip at OOB ptr=262129,n=0', [262129, 0]],
      ['zero-trip at OOB ptr=-16,n=0', [-16, 0]],
      ['u32 wrap ptr=-16,n=4', [-16, 4]],
      ['u32 wrap ptr=-4,n=4', [-4, 4]],
      ['u32 wrap ptr=2147483640,n=8', [2147483640, 8]],
    ],
  },
  k2_f32x4_axpy: {
    // memory = 256 KiB; axpy(a, b, out, n, s) v128 loads a/b and v128 stores out.
    fn: 'axpy',
    cases: [
      ['normal n=0', [0, 65536, 131072, 0, 1.5]],
      ['normal n=4', [0, 65536, 131072, 4, 1.5]],
      ['normal n=5', [0, 65536, 131072, 5, 1.5]],
      ['normal n=8', [0, 65536, 131072, 8, 1.5]],
      ['normal n=17', [0, 65536, 131072, 17, 1.5]],
      ['last valid out ptr=262128,n=4', [0, 65536, 262128, 4, 1.5]],
      ['last 1 byte OOB out ptr=262129,n=4', [0, 65536, 262129, 4, 1.5]],
      ['2nd iteration OOB out ptr=262128,n=8', [0, 65536, 262128, 8, 1.5]],
      ['last 1 byte OOB a ptr=65521,n=4', [65521, 131072, 196608, 4, 1.5]],
      ['u32 wrap a=-16,n=4', [-16, 65536, 131072, 4, 1.5]],
      ['u32 wrap out=-16,n=4', [0, 65536, -16, 4, 1.5]],
      ['zero-trip at OOB out ptr=262129,n=0', [0, 65536, 262129, 0, 1.5]],
    ],
  },
  k3_i32x4_dot: {
    // memory = 128 KiB (131072 bytes); dot(p, q, n) v128 loads i16 pairs at p/q + (i<<1), i += 8.
    fn: 'dot',
    cases: [
      ['normal n=0', [0, 65536, 0]],
      ['normal n=1', [0, 65536, 1]],
      ['normal n=7', [0, 65536, 7]],
      ['normal n=8', [0, 65536, 8]],
      ['normal n=9', [0, 65536, 9]],
      ['normal n=257', [0, 65536, 257]],
      ['last valid q ptr=131056,n=8', [0, 131056, 8]],
      ['last 1 byte OOB q ptr=131057,n=8', [0, 131057, 8]],
      ['last 1 byte OOB p ptr=131057,n=8', [131057, 0, 8]],
      ['2nd iteration OOB q ptr=131056,n=16', [0, 131056, 16]],
      ['zero-trip at OOB q ptr=131057,n=0', [0, 131057, 0]],
      ['u32 wrap p=-16,n=8', [-16, 0, 8]],
      ['u32 wrap q=-16,n=8', [0, -16, 8]],
    ],
  },
  k4_v128_copy: {
    // memory = 320 KiB (327680 bytes); copy(dst, src, n) v128 load/store at src/dst + i, i += 16.
    fn: 'copy',
    cases: [
      ['normal n=0', [131072, 0, 0]],
      ['normal n=1', [131072, 0, 1]],
      ['normal n=15', [131072, 0, 15]],
      ['normal n=16', [131072, 0, 16]],
      ['normal n=17', [131072, 0, 17]],
      ['normal n=31', [131072, 0, 31]],
      ['normal n=32', [131072, 0, 32]],
      ['normal n=33', [131072, 0, 33]],
      ['normal n=1025', [131072, 0, 1025]],
      ['last valid dst ptr=327664,n=16', [327664, 0, 16]],
      ['last 1 byte OOB dst ptr=327665,n=16', [327665, 0, 16]],
      ['2nd iteration OOB dst ptr=327664,n=32', [327664, 0, 32]],
      ['2nd iteration OOB src ptr=327664,n=32', [131072, 327664, 32]],
      ['zero-trip at OOB dst ptr=327665,n=0', [327665, 0, 0]],
      ['negative n=-1', [131072, 0, -1]],
      ['u32 wrap dst=-16,n=16', [-16, 0, 16]],
      ['u32 wrap src=-16,n=16', [131072, -16, 16]],
    ],
  },
}

// ---------------------------------------------------------------------------
// Small side-effecting loop module (for trap-order / slow-path checks)
// ---------------------------------------------------------------------------

function uleb(v) {
  const out = []
  do {
    let b = v & 0x7f
    v >>>= 7
    if (v !== 0) b |= 0x80
    out.push(b)
  } while (v !== 0)
  return out
}
function sleb(v) {
  const out = []
  let more = true
  while (more) {
    let b = v & 0x7f
    v >>= 7
    if ((v === 0 && (b & 0x40) === 0) || (v === -1 && (b & 0x40) !== 0)) more = false
    else b |= 0x80
    out.push(b)
  }
  return out
}
function strBytes(s) {
  const b = Buffer.from(s, 'utf8')
  return [...uleb(b.length), ...b]
}
function section(id, payload) {
  return [id, ...uleb(payload.length), ...payload]
}
function vec(items) {
  const flat = []
  for (const it of items) flat.push(...it)
  return [...uleb(items.length), ...flat]
}
function funcType(params, results) {
  return [0x60, ...uleb(params.length), ...params, ...uleb(results.length), ...results]
}
function funcBody(locals, body) {
  const encLocals = locals.map(([count, type]) => [...uleb(count), type])
  const bytes = [...vec(encLocals), ...body, 0x0b]
  return [...uleb(bytes.length), ...bytes]
}
function buildModule({ types, funcs, memories, exports, bodies }) {
  const parts = [0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00]
  if (types.length) parts.push(...section(1, vec(types)))
  if (funcs.length) parts.push(...section(3, vec(funcs.map((t) => uleb(t)))))
  if (memories.length) parts.push(...section(5, vec(memories)))
  if (exports.length) parts.push(...section(7, vec(exports)))
  if (bodies.length) parts.push(...section(10, vec(bodies)))
  return Buffer.from(parts)
}

// A 1-page module with two functions:
//   f(n): i=0; while i<n { mem[i]=0xCD; load_i32(i); i+=4 }  (slow-path trap at i=65536)
//   g(n): i=0; while i<n { mem[i]=0xCD; load_i32(i-16); i+=4 } (u32 wrap trap at i=0)
// Both export the memory as "mem".
function buildSideEffectModule() {
  const I32 = 0x7f
  const VOID = 0x40
  function loopBody(addrExpr) {
    return [
      0x41, 0x00, 0x21, 0x01, // i = 0
      0x02, VOID, // block
      0x03, VOID, // loop
      0x20, 0x01, 0x20, 0x00, 0x4f, // i >=_u n
      0x0d, 0x01, // br_if 1 (done)
      // mem[i] = 0xCD
      0x20, 0x01, 0x41, ...sleb(0xcd), 0x3a, 0x00, 0x00,
      // drop load_i32(addrExpr)
      ...addrExpr,
      0x28, 0x02, 0x00,
      0x1a, // drop
      // i += 4
      0x20, 0x01, 0x41, 0x04, 0x6a, 0x21, 0x01,
      0x0c, 0x00, // br 0
      0x0b, // end loop
      0x0b, // end block
      0x41, 0x00, // return 0
    ]
  }
  const fBody = loopBody([0x20, 0x01])
  const gBody = loopBody([0x20, 0x01, 0x41, ...sleb(-16), 0x6a])
  return buildModule({
    types: [funcType([I32], [I32])],
    funcs: [0, 0],
    memories: [[0x00, ...uleb(1)]], // 1 page = 65536 bytes
    exports: [
      [...strBytes('f'), 0x00, ...uleb(0)],
      [...strBytes('g'), 0x00, ...uleb(1)],
      [...strBytes('mem'), 0x02, ...uleb(0)],
    ],
    bodies: [funcBody([[1, I32]], fBody), funcBody([[1, I32]], gBody)],
  })
}


// A 1-page module with a do-while (bottom exit) sum loop and a parallel-pointer
// increment copy loop, to exercise the non-K1-K4 counted-loop shapes.
function buildExtraLoopModule() {
  const I32 = 0x7f
  const VOID = 0x40
  // dw(p, n): do { acc += load_i32(p + (i<<2)); i += 4 } while (i <_s n); return acc
  const dwBody = [
    0x03, VOID, // loop
    0x20, 0x03, // acc
    0x20, 0x00, // p
    0x20, 0x02, // i
    0x41, 0x02, 0x74, 0x6a, // (i<<2) + p
    0x28, 0x02, 0x00, // i32.load
    0x6a, 0x21, 0x03, // add, local.set acc
    0x20, 0x02, 0x41, 0x04, 0x6a, 0x21, 0x02, // i += 4
    0x20, 0x02, 0x20, 0x01, 0x48, // i <_s n
    0x0d, 0x00, // br_if loop
    0x0b, // end loop
    0x20, 0x03,
  ]
  // ptr(p, q, end): while (p <_u end) { store(q, load(p)+1); acc += load(p); p+=4; q+=4 }
  const ptrBody = [
    0x02, VOID, // block
    0x03, VOID, // loop
    0x20, 0x00, 0x20, 0x02, 0x4f, // p >=_u end
    0x0d, 0x01, // br_if block
    0x20, 0x01, // q
    0x20, 0x00, 0x28, 0x02, 0x00, 0x41, 0x01, 0x6a, // load(p)+1
    0x36, 0x02, 0x00, // i32.store
    0x20, 0x03, 0x20, 0x00, 0x28, 0x02, 0x00, 0x6a, 0x21, 0x03,
    0x20, 0x00, 0x41, 0x04, 0x6a, 0x21, 0x00,
    0x20, 0x01, 0x41, 0x04, 0x6a, 0x21, 0x01,
    0x0c, 0x00, // br loop
    0x0b, // end loop
    0x0b, // end block
    0x20, 0x03,
  ]
  return buildModule({
    types: [funcType([I32, I32], [I32]), funcType([I32, I32, I32], [I32])],
    funcs: [0, 1],
    memories: [[0x00, ...uleb(1)]],
    exports: [
      [...strBytes('dw'), 0x00, ...uleb(0)],
      [...strBytes('ptr'), 0x00, ...uleb(1)],
      [...strBytes('mem'), 0x02, ...uleb(0)],
    ],
    bodies: [funcBody([[2, I32]], dwBody), funcBody([[1, I32]], ptrBody)],
  })
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

async function main() {
  const opts = parseArgs(process.argv.slice(2))
  const tmp = mkdtempSync(join(tmpdir(), 'loop-unroll-'))
  let failures = 0
  let checks = 0
  const report = []
  function check(name, ok, detail) {
    checks++
    if (!ok) {
      failures++
      console.log(`FAIL ${name}${detail ? ': ' + detail : ''}`)
    }
    report.push({ name, ok, detail })
  }

  try {
    const workloads = getWorkloads('simd')
    for (const w of workloads) {
      console.log(`\n== ${w.name} ==`)
      const input = join(tmp, `${w.name}.wasm`)
      writeFileSync(input, w.bytes)
      const modName = `lu_${w.name.replace(/[^a-z0-9]/g, '_')}`
      const outDir = join(tmp, w.name)
      const t0 = Date.now()
      run(ROOT, 'moon', [
        'run',
        'cmd/main',
        '--target',
        'native',
        '--',
        '--simd',
        'native',
        input,
        outDir,
        modName,
      ])
      const transpileMs = Date.now() - t0
      console.log(`  transpiled in ${transpileMs} ms`)

      // ---- V8 oracle for f(n) over many lengths ----
      const candidateLengths = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 15, 16, 17, 18, 19, 20, 21, 22, 23, 31, 32,
        33, 63, 64, 65, 127, 128, 129, 255, 256, 257, 1023, 1024, 1025, 4095, 4096,
        4097, 16383, 16384, 16385, 32767, 32768, 32769, 65535, 65536, 65537, 131071,
        131072, 131073, 196607, 196608, 196609,
      ]
      const oracleF = new Map()
      for (const n of candidateLengths) {
        oracleF.set(n, callFresh(w.bytes, 'f', [n]))
      }
      const safeCases = []
      const trapLengths = []
      for (const n of candidateLengths) {
        const o = oracleF.get(n)
        if (o.trap) trapLengths.push(n)
        else safeCases.push([n, o.value])
      }
      console.log(
        `  oracle f(n): ${safeCases.length} non-trap lengths, ${trapLengths.length} trap lengths`,
      )

      // ---- Build generated wasm runner ----
      const wasmRunner = writeRunner(outDir, modName, w)
      run(outDir, 'moon', ['build', '--target', 'wasm', '--release', 'runner_wasm'])
      const wasmPath = findFile(outDir, '/runner_wasm.wasm')
      if (!wasmPath) throw new Error(`runner_wasm.wasm not found under ${outDir}`)
      const genBytes = readFileSync(wasmPath)
      // sanity: generated wasm exports all expected functions
      const genExports = Object.keys(instantiate(genBytes).exports)
      for (const fn of KERNEL_EXPORTS[w.name]) {
        check(`${w.name}: generated wasm exports ${fn}`, genExports.includes(fn), genExports.join(','))
      }

      // ---- wasm target: f(n) differential including trap equivalence ----
      for (const n of candidateLengths) {
        const o = oracleF.get(n)
        const g = callFresh(genBytes, 'f', [n])
        check(
          `${w.name}: wasm f(${n}) == V8 (${fmtOutcome(o)})`,
          sameOutcome(o, g),
          `oracle=${fmtOutcome(o)} generated=${fmtOutcome(g)}`,
        )
      }
      // trap lengths explicitly (also covered above)
      console.log(`  wasm f(n) trap lengths: ${trapLengths.join(', ') || '(none)'}`)

      // ---- wasm target: direct kernel boundary cases ----
      const bc = BOUNDARY_CASES[w.name]
      for (const [label, args] of bc.cases) {
        const o = callFresh(w.bytes, bc.fn, args)
        const g = callFresh(genBytes, bc.fn, args)
        check(
          `${w.name}: wasm ${bc.fn}(${args.join(',')}) [${label}] == V8 (${fmtOutcome(o)})`,
          sameOutcome(o, g),
          `oracle=${fmtOutcome(o)} generated=${fmtOutcome(g)}`,
        )
      }

      // ---- native / js / wasm-gc via moon test ----
      const testDir = writeTestRunner(outDir, modName, w, safeCases)
      for (const target of opts.targets) {
        const t1 = Date.now()
        let outText
        let ok = true
        try {
          outText = run(outDir, 'moon', ['test', '--target', target, 'runner_test']).toString()
        } catch (e) {
          ok = false
          outText = `${e.stdout ?? ''}\n${e.stderr ?? ''}`
        }
        const passed = /failed: 0/.test(outText)
        check(
          `${w.name}: moon test --target ${target} runner_test (${safeCases.length} oracle cases)`,
          ok && passed,
          outText.trim().split('\n').slice(-4).join(' | '),
        )
        console.log(`  moon test --target ${target}: ${Date.now() - t1} ms`)
      }
    }

    // ---- Side-effecting loop: slow path trap and side-effect order ----
    console.log('\n== side-effect / slow-path trap order ==')
    const seBytes = buildSideEffectModule()
    const seInput = join(tmp, 'side_effect.wasm')
    writeFileSync(seInput, seBytes)
    const seMod = 'lu_side_effect'
    const seOut = join(tmp, 'side_effect')
    run(ROOT, 'moon', [
      'run', 'cmd/main', '--target', 'native', '--', '--simd', 'native', seInput, seOut, seMod,
    ])
    const seRunner = join(seOut, 'runner_se')
    mkdirSync(seRunner, { recursive: true })
    writeFileSync(
      join(seRunner, 'moon.pkg'),
      `import { "${seMod}/boot" @boot }\noptions(link: { "wasm": { "exports": ["run:run", "run_g:run_g", "mem_byte:mem_byte"] } })\n`,
    )
    writeFileSync(
      join(seRunner, 'runner.mbt'),
      [
        'let m : @boot.Module = @boot.Module::new()',
        'pub fn run(n : Int) -> Int { m.f(n) }',
        'pub fn run_g(n : Int) -> Int { m.g(n) }',
        'pub fn mem_byte(addr : Int) -> Int {',
        '  let s = m.snapshot()',
        "  if s.mem_data[addr] == b'\\xcd' { 1 } else { 0 }",
        '}',
        '',
      ].join('\n'),
    )
    run(seOut, 'moon', ['build', '--target', 'wasm', '--release', 'runner_se'])
    const seWasmPath = findFile(seOut, '/runner_se.wasm')
    const seGen = readFileSync(seWasmPath)

    // Original: same instance, call, catch trap, then inspect memory.
    const origInst = instantiate(seBytes)
    const origTrap = callExisting(origInst, 'f', [65540])
    const origMem = new Uint8Array(origInst.exports.mem.buffer)
    const genInst = instantiate(seGen)
    const genTrap = callExisting(genInst, 'run', [65540])
    check('side-effect f(65540): original traps', origTrap.trap, fmtOutcome(origTrap))
    check('side-effect f(65540): generated slow path traps', genTrap.trap, fmtOutcome(genTrap))
    for (const addr of [0, 1, 2, 3, 100, 4096, 65532, 65535]) {
      const origByte = origMem[addr] === 0xcd ? 1 : 0
      let genByte = -1
      try {
        genByte = genInst.exports.mem_byte(addr) | 0
      } catch (e) {
        genByte = -1
      }
      check(
        `side-effect f(65540): mem[${addr}] after trap matches (0xcd=1)`,
        origByte === genByte,
        `original=${origByte} generated=${genByte}`,
      )
    }

    // Wrap-boundary g(n): store mem[0]=0xCD, then i32.load at i-16 (unsigned wrap) traps.
    const origInst2 = instantiate(seBytes)
    const origTrap2 = callExisting(origInst2, 'g', [8])
    const origMem2 = new Uint8Array(origInst2.exports.mem.buffer)
    const genInst2 = instantiate(seGen)
    const genTrap2 = callExisting(genInst2, 'run_g', [8])
    check('side-effect g(8): original traps on u32-wrap address', origTrap2.trap, fmtOutcome(origTrap2))
    check('side-effect g(8): generated slow path traps on u32-wrap address', genTrap2.trap, fmtOutcome(genTrap2))
    check('side-effect g(8): original stored mem[0]=0xCD before trap', origMem2[0] === 0xcd, String(origMem2[0]))
    check(
      'side-effect g(8): generated mem[0] after trap matches',
      (origMem2[0] === 0xcd ? 1 : 0) === (genInst2.exports.mem_byte(0) | 0),
      `original=${origMem2[0]} generated=${genInst2.exports.mem_byte(0)}`,
    )
    for (const addr of [1, 2, 3, 100]) {
      const origByte = origMem2[addr] === 0xcd ? 1 : 0
      const genByte = genInst2.exports.mem_byte(addr) | 0
      check(
        `side-effect g(8): mem[${addr}] after trap matches (0xcd=1)`,
        origByte === genByte,
        `original=${origByte} generated=${genByte}`,
      )
    }

    // Zero-trip: f(0) does not trap and leaves mem[0] untouched.
    const origInst3 = instantiate(seBytes)
    const origZero = callExisting(origInst3, 'f', [0])
    const origMem3 = new Uint8Array(origInst3.exports.mem.buffer)
    const genInst3 = instantiate(seGen)
    const genZero = callExisting(genInst3, 'run', [0])
    const genZeroByte = genInst3.exports.mem_byte(0) | 0
    check('side-effect f(0): original zero-trip no trap', !origZero.trap, fmtOutcome(origZero))
    check('side-effect f(0): generated zero-trip no trap', !genZero.trap, fmtOutcome(genZero))
    check(
      'side-effect f(0): mem[0] untouched',
      (origMem3[0] === 0xcd ? 1 : 0) === genZeroByte,
      `original=${origMem3[0]} generated=${genZeroByte}`,
    )

    // ---- Extra loop shapes: do-while bottom exit and parallel pointer increments ----
    console.log('\n== extra loop shapes: do-while / parallel pointers ==')
    const extraBytes = buildExtraLoopModule()
    const extraInput = join(tmp, 'extra_loops.wasm')
    writeFileSync(extraInput, extraBytes)
    const extraMod = 'lu_extra_loops'
    const extraOut = join(tmp, 'extra_loops')
    run(ROOT, 'moon', [
      'run', 'cmd/main', '--target', 'native', '--', '--simd', 'native', extraInput, extraOut, extraMod,
    ])
    const extraRunner = join(extraOut, 'runner_extra')
    mkdirSync(extraRunner, { recursive: true })
    writeFileSync(
      join(extraRunner, 'moon.pkg'),
      `import { "${extraMod}/boot" @boot }\noptions(link: { "wasm": { "exports": ["dw:dw", "ptr:ptr"] } })\n`,
    )
    writeFileSync(
      join(extraRunner, 'runner.mbt'),
      [
        'let m : @boot.Module = @boot.Module::new()',
        'pub fn dw(p : Int, n : Int) -> Int { m.dw(p, n) }',
        'pub fn ptr(p : Int, q : Int, e : Int) -> Int { m.ptr(p, q, e) }',
        '',
      ].join('\n'),
    )
    run(extraOut, 'moon', ['build', '--target', 'wasm', '--release', 'runner_extra'])
    const extraWasmPath = findFile(extraOut, '/runner_extra.wasm')
    const extraGen = readFileSync(extraWasmPath)
    let dwChecks = 0
    let ptrChecks = 0
    for (const n of [0, 1, 2, 3, 4, 5, 7, 8, 9, 12, 13, 16, 17, 64, 100, 4096, 4097]) {
      for (const p of [0, 4, 100, 65520]) {
        const o = callFresh(extraBytes, 'dw', [p, n])
        const g = callFresh(extraGen, 'dw', [p, n])
        check(
          `extra: wasm dw(${p},${n}) == V8 (${fmtOutcome(o)})`,
          sameOutcome(o, g),
          `oracle=${fmtOutcome(o)} generated=${fmtOutcome(g)}`,
        )
        dwChecks++
      }
    }
    const ptrCases = [
      [0, 4096, 0], [0, 4096, 4], [0, 4096, 5], [0, 4096, 8], [0, 4096, 9], [0, 4096, 16],
      [0, 4096, 17], [0, 4096, 64], [0, 4096, 4096], [0, 4096, 4097], [100, 10000, 500],
      [0, 4096, 60000], [0, 0, 16], [0, 0, 0], [4096, 0, 8192], [0, 4096, 65520],
      [0, 4096, 65536], [-16, 4096, 16], [0, -16, 16], [0, 4096, -1], [65520, 4096, 65536],
    ]
    for (const [p, q, e] of ptrCases) {
      const o = callFresh(extraBytes, 'ptr', [p, q, e])
      const g = callFresh(extraGen, 'ptr', [p, q, e])
      check(
        `extra: wasm ptr(${p},${q},${e}) == V8 (${fmtOutcome(o)})`,
        sameOutcome(o, g),
        `oracle=${fmtOutcome(o)} generated=${fmtOutcome(g)}`,
      )
      ptrChecks++
    }
    console.log(`  dw checks=${dwChecks}, ptr checks=${ptrChecks}`)

    console.log(`\n[loop_unroll] checks=${checks} failures=${failures}`)
    if (!opts.keep) rmSync(tmp, { recursive: true, force: true })
    else console.log(`[loop_unroll] kept temp dir: ${tmp}`)
    process.exit(failures === 0 ? 0 : 1)
  } catch (e) {
    console.error(e)
    if (!opts.keep) rmSync(tmp, { recursive: true, force: true })
    else console.log(`[loop_unroll] kept temp dir: ${tmp}`)
    process.exit(2)
  }
}

await main()
