// Phase 22 (R22-01): End-to-end JS execution test verifying exact bit
// preservation across all 9 float32 bit patterns (including sNaNs 0x7fa00001,
// 0x7f800001, 0xffa00001) and f64x2 sNaN when the same v128 value feeds BOTH
// floating-point arithmetic (f32x4.sqrt / f32x4.add) AND raw bit observation
// (i32x4.extract_lane / v128.store / mutable local / loop / select),
// compared directly against Node.js native WebAssembly.Instance.
import test from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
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
const V128 = 0x7b

function buildSimdBitExactWasm() {
  // Types:
  // 0: (i32, i32) -> i32   mixed_load_sqrt_extract_store(src, dst)
  // 1: (i32, i32) -> i32   mixed_local_loop(src, iters)
  // 2: (i32, i32) -> i32   mixed_select(src, cond)
  // 3: (i32, i32) -> i64   mixed_f64x2(src, dst)
  const typeSec = sec(1, [
    ...uleb(4),
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I32, I32, 1, I64,
  ])

  const funcSec = sec(3, [...uleb(4), 0, 1, 2, 3])
  const memSec = sec(5, [...uleb(1), 0x00, ...uleb(1)])
  const exportSec = sec(7, [
    ...uleb(5),
    ...str('memory'), 0x02, 0,
    ...str('mixed_load_sqrt_extract_store'), 0x00, 0,
    ...str('mixed_local_loop'), 0x00, 1,
    ...str('mixed_select'), 0x00, 2,
    ...str('mixed_f64x2'), 0x00, 3,
  ])

  // Func 0: mixed_load_sqrt_extract_store(src: i32, dst: i32) -> i32
  // local 2: v128
  // v = v128.load(src);
  // drop(f32x4.add(f32x4.sqrt(v), v));   // heavy RepF32x4 votes (20+)
  // v128.store(dst, v);                   // raw bit store
  // return i32x4.extract_lane 0 (v);      // raw bit extract
  const f0 = funcBody([[1, V128]], [
    0x20, 0, 0xfd, ...uleb(0), 0x04, 0x00, // local.get 0; v128.load align=4 offset=0
    0x22, 2,                               // local.tee 2
    0xfd, ...uleb(227),                    // f32x4.sqrt
    0x20, 2,                               // local.get 2
    0xfd, ...uleb(228),                    // f32x4.add
    0x1a,                                  // drop
    0x20, 1,                               // local.get 1 (dst)
    0x20, 2,                               // local.get 2
    0xfd, ...uleb(11), 0x04, 0x00,         // v128.store align=4 offset=0
    0x20, 2,                               // local.get 2
    0xfd, ...uleb(27), 0x00,               // i32x4.extract_lane 0
  ])

  // Func 1: mixed_local_loop(src: i32, iters: i32) -> i32
  // local 2: v128 (loaded from src, mutated via self-copy in loop)
  // In loop: drop(f32x4.add(local 2, local 2)); local.set 2 (local.get 2); iters--; br_if 0
  // After loop: return i32x4.extract_lane 0 (local 2)
  const f1 = funcBody([[1, V128]], [
    0x20, 0, 0xfd, ...uleb(0), 0x04, 0x00,
    0x21, 2,
    0x03, 0x40,                            // loop
      0x20, 2, 0x20, 2, 0xfd, ...uleb(228), 0x1a, // drop(f32x4.add(v, v))
      0x20, 2, 0x21, 2,                    // local.set 2 (local.get 2)
      0x20, 1, 0x41, ...sleb(1), 0x6b,     // iters - 1
      0x22, 1, 0x0d, 0x00,                 // local.tee 1; br_if 0
    0x0b,                                  // end loop
    0x20, 2, 0xfd, ...uleb(27), 0x00,      // i32x4.extract_lane 0
  ])

  // Func 2: mixed_select(src: i32, cond: i32) -> i32
  // v = v128.load(src); q = f32x4.sqrt(v); s = select(v, q, cond); return i32x4.extract_lane 0 (s)
  const f2 = funcBody([[1, V128]], [
    0x20, 0, 0xfd, ...uleb(0), 0x04, 0x00,
    0x22, 2,                               // v
    0x20, 2, 0xfd, ...uleb(227),           // f32x4.sqrt(v)
    0x20, 1,                               // cond
    0x1b,                                  // select (returns v when cond != 0)
    0xfd, ...uleb(27), 0x00,               // i32x4.extract_lane 0
  ])

  // Func 3: mixed_f64x2(src: i32, dst: i32) -> i64
  const f3 = funcBody([[1, V128]], [
    0x20, 0, 0xfd, ...uleb(0), 0x04, 0x00,
    0x22, 2,
    0xfd, ...uleb(239),                    // f64x2.sqrt
    0x1a,
    0x20, 1, 0x20, 2, 0xfd, ...uleb(11), 0x04, 0x00,
    0x20, 2, 0xfd, ...uleb(29), 0x00,      // i64x2.extract_lane 0
  ])

  const codeSec = sec(10, [...uleb(4), ...f0, ...f1, ...f2, ...f3])
  return Uint8Array.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, ...typeSec, ...funcSec, ...memSec, ...exportSec, ...codeSec])
}

const NINE_F32_PATTERNS = [
  0x7fa00001, // positive sNaN with payload
  0x7f800001, // smallest positive sNaN
  0xffa00001, // negative sNaN with payload
  0x7fc00001, // positive qNaN with payload
  0x80000000, // -0.0
  0x00000000, // +0.0
  0x7f800000, // +Inf
  0xff800000, // -Inf
  0x00000001, // smallest positive subnormal
]

test('R22-01 end-to-end JS: all 9 float32 bit patterns + f64x2 sNaN match native WebAssembly bit-for-bit', async () => {
  assert.ok(existsSync(CLI), `CLI binary not found at ${CLI}; run moon build --target native --release cmd/main`)
  const work = mkdtempSync(join(tmpdir(), 'unwasm-p22-simd-e2e-'))
  try {
    const wasmBytes = buildSimdBitExactWasm()
    const wasmPath = join(work, 'simd_bit_exact.wasm')
    const outDir = join(work, 'gen')
    writeFileSync(wasmPath, wasmBytes)

    // 1. Transpile Wasm -> MoonBit
    const tr = spawnSync(CLI, [wasmPath, outDir, 'p22/simd_bit_exact'], { encoding: 'utf8' })
    assert.equal(tr.status, 0, `transpile failed:\n${tr.stdout}\n${tr.stderr}`)

    // 2. Add a small runner package inside generated module that exercises all 9 patterns + f64x2
    const runnerDir = join(outDir, 'runner')
    mkdirSync(runnerDir, { recursive: true })
    writeFileSync(
      join(runnerDir, 'moon.pkg'),
      `import {
  "p22/simd_bit_exact/boot",
}

pkgtype(kind: "executable")
`,
    )

    const patternsLiteral = NINE_F32_PATTERNS.map((u) => `0x${u.toString(16).padStart(8, '0')}U.reinterpret_as_int()`).join(', ')
    writeFileSync(
      join(runnerDir, 'main.mbt'),
      `///|
fn main {
  let m = @boot.Module::new()
  let mem = m.memory()
  let patterns : Array[Int] = [${patternsLiteral}]
  for p in patterns {
    mem.store_i32(0, p)
    mem.store_i32(4, p)
    mem.store_i32(8, p)
    mem.store_i32(12, p)
    let e0 = m.mixed_load_sqrt_extract_store(0, 16)
    let s0 = mem.load_i32(16)
    let e1 = m.mixed_local_loop(0, 3)
    let e2 = m.mixed_select(0, 1)
    println("F32|\\{p.reinterpret_as_uint()}|\\{e0.reinterpret_as_uint()}|\\{s0.reinterpret_as_uint()}|\\{e1.reinterpret_as_uint()}|\\{e2.reinterpret_as_uint()}")
  }
  let f64_snan : Int64 = 0x7ff0000000000001UL.reinterpret_as_int64()
  mem.store_i64(32, f64_snan)
  mem.store_i64(40, f64_snan)
  let d0 = m.mixed_f64x2(32, 48)
  let ds = mem.load_i64(48)
  println("F64|\\{f64_snan.reinterpret_as_uint64()}|\\{d0.reinterpret_as_uint64()}|\\{ds.reinterpret_as_uint64()}")
}
`,
    )

    // 3. Run transpiled MoonBit on BOTH JS and Native targets
    const jsRun = spawnSync('moon', ['run', '--target', 'js', '--release', 'runner'], { cwd: outDir, encoding: 'utf8' })
    assert.equal(jsRun.status, 0, `moon run --target js failed:\n${jsRun.stdout}\n${jsRun.stderr}`)

    const natRun = spawnSync('moon', ['run', '--target', 'native', '--release', 'runner'], { cwd: outDir, encoding: 'utf8' })
    assert.equal(natRun.status, 0, `moon run --target native failed:\n${natRun.stdout}\n${natRun.stderr}`)

    // 4. Oracle: Native Node.js WebAssembly.Instance
    const mod = new WebAssembly.Module(wasmBytes)
    const inst = new WebAssembly.Instance(mod)
    const memView = new DataView(inst.exports.memory.buffer)
    const expectedLines = []
    for (const pat of NINE_F32_PATTERNS) {
      for (let off = 0; off < 16; off += 4) memView.setUint32(off, pat, true)
      const e0 = inst.exports.mixed_load_sqrt_extract_store(0, 16) >>> 0
      const s0 = memView.getUint32(16, true) >>> 0
      const e1 = inst.exports.mixed_local_loop(0, 3) >>> 0
      const e2 = inst.exports.mixed_select(0, 1) >>> 0
      expectedLines.push(`F32|${pat >>> 0}|${e0}|${s0}|${e1}|${e2}`)
    }
    const f64Snan = 0x7ff0000000000001n
    memView.setBigUint64(32, f64Snan, true)
    memView.setBigUint64(40, f64Snan, true)
    const d0 = BigInt.asUintN(64, inst.exports.mixed_f64x2(32, 48))
    const ds = memView.getBigUint64(48, true)
    expectedLines.push(`F64|${f64Snan}|${d0}|${ds}`)

    const jsLines = jsRun.stdout.trim().split('\n').filter((l) => l.startsWith('F32|') || l.startsWith('F64|'))
    const natLines = natRun.stdout.trim().split('\n').filter((l) => l.startsWith('F32|') || l.startsWith('F64|'))

    assert.deepEqual(jsLines, expectedLines, 'JS output must match native WebAssembly bit-for-bit across all 9 f32 patterns + f64x2')
    assert.deepEqual(natLines, expectedLines, 'Native output must match native WebAssembly bit-for-bit across all 9 f32 patterns + f64x2')
  } finally {
    rmSync(work, { recursive: true, force: true })
  }
})
