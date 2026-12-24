// Phase 22 (R22-01 / P2-02): End-to-end observable SIMD mixed-use regression test.
// Verifies that when the same v128 value feeds BOTH floating-point arithmetic
// AND raw bit observation across:
//   - straight-line load + f32x4.sqrt/add + raw store/extract
//   - mutable local + loop-carried value
//   - select (both cond=0 and cond=1)
//   - block / if-else v128 result
//   - i8x16.shuffle + v128.bitselect
//   - f64x2.sqrt/add + raw store/extract
// BOTH the arithmetic result AND the original raw bits are stored to independent
// memory regions (nothing is `drop`ped), neither is eliminated by DCE in generated
// MoonBit, raw bits match native WebAssembly bit-for-bit, and arithmetic results
// match per Wasm IEEE-754 NaN semantics on BOTH MoonBit JS and MoonBit Native.
import test from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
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

function isF32NaN(u32) {
  return ((u32 & 0x7f800000) === 0x7f800000) && ((u32 & 0x007fffff) !== 0)
}

function isF64NaN(u64) {
  return ((u64 & 0x7ff0000000000000n) === 0x7ff0000000000000n) && ((u64 & 0x000fffffffffffffn) !== 0n)
}

function assertF32ArithMatch(actualU32, expectedU32, label) {
  if (isF32NaN(expectedU32)) {
    assert.ok(isF32NaN(actualU32), `${label}: expected NaN (oracle=0x${expectedU32.toString(16)}), got 0x${actualU32.toString(16)}`)
  } else {
    assert.equal(actualU32 >>> 0, expectedU32 >>> 0, `${label}: exact f32 arith mismatch`)
  }
}

function assertF64ArithMatch(actualU64, expectedU64, label) {
  if (isF64NaN(expectedU64)) {
    assert.ok(isF64NaN(actualU64), `${label}: expected f64 NaN (oracle=0x${expectedU64.toString(16)}), got 0x${actualU64.toString(16)}`)
  } else {
    assert.equal(actualU64, expectedU64, `${label}: exact f64 arith mismatch`)
  }
}

function buildObservableSimdWasm() {
  // Types:
  // 0: (i32, i32, i32) -> i32       mixed_load_sqrt_add(src, raw_dst, arith_dst)
  // 1: (i32, i32, i32, i32) -> i32  mixed_local_loop(src, iters, raw_dst, arith_dst)
  // 2: (i32, i32, i32, i32) -> i32  mixed_select(src, cond, raw_dst, arith_dst)
  // 3: (i32, i32, i32, i32) -> i32  mixed_block_if(src, cond, raw_dst, arith_dst)
  // 4: (i32, i32, i32, i32) -> i32  mixed_shuffle_bitselect(src, mask_ptr, raw_dst, arith_dst)
  // 5: (i32, i32, i32) -> i64       mixed_f64x2(src, raw_dst, arith_dst)
  const typeSec = sec(1, [
    ...uleb(6),
    0x60, 3, I32, I32, I32, 1, I32,
    0x60, 4, I32, I32, I32, I32, 1, I32,
    0x60, 4, I32, I32, I32, I32, 1, I32,
    0x60, 4, I32, I32, I32, I32, 1, I32,
    0x60, 4, I32, I32, I32, I32, 1, I32,
    0x60, 3, I32, I32, I32, 1, I64,
  ])

  const funcSec = sec(3, [...uleb(6), 0, 1, 2, 3, 4, 5])
  const memSec = sec(5, [...uleb(1), 0x00, ...uleb(1)])
  const exportSec = sec(7, [
    ...uleb(7),
    ...str('memory'), 0x02, 0,
    ...str('mixed_load_sqrt_add'), 0x00, 0,
    ...str('mixed_local_loop'), 0x00, 1,
    ...str('mixed_select'), 0x00, 2,
    ...str('mixed_block_if'), 0x00, 3,
    ...str('mixed_shuffle_bitselect'), 0x00, 4,
    ...str('mixed_f64x2'), 0x00, 5,
  ])

  // f0: mixed_load_sqrt_add(src, raw_dst, arith_dst) -> i32
  // local 3: v128
  // v = v128.load(src)
  // v128.store(arith_dst, f32x4.add(f32x4.sqrt(v), v))
  // v128.store(raw_dst, v)
  // return i32x4.extract_lane 0 (v)
  const f0 = funcBody([[1, V128]], [
    0x20, 0, 0xfd, ...uleb(0), 0x04, 0x00, // v = v128.load(src)
    0x21, 3,                               // local.set 3
    0x20, 2,                               // arith_dst
    0x20, 3, 0xfd, ...uleb(227),           // f32x4.sqrt(v)
    0x20, 3, 0xfd, ...uleb(228),           // f32x4.add(..., v)
    0xfd, ...uleb(11), 0x04, 0x00,         // v128.store(arith_dst, arith)
    0x20, 1,                               // raw_dst
    0x20, 3,                               // v
    0xfd, ...uleb(11), 0x04, 0x00,         // v128.store(raw_dst, v)
    0x20, 3, 0xfd, ...uleb(27), 0x00,      // i32x4.extract_lane 0 (v)
  ])

  // f1: mixed_local_loop(src, iters, raw_dst, arith_dst) -> i32
  // local 4: v (mutable v128), local 5: acc (mutable v128)
  // Loop updates acc = f32x4.add(f32x4.sqrt(v), v) and copies v -> v;
  // stores v to raw_dst and acc to arith_dst.
  const f1 = funcBody([[2, V128]], [
    0x20, 0, 0xfd, ...uleb(0), 0x04, 0x00, // v = v128.load(src)
    0x21, 4,
    0x03, 0x40, // loop
      0x20, 4, 0xfd, ...uleb(227),         // f32x4.sqrt(v)
      0x20, 4, 0xfd, ...uleb(228),         // f32x4.add(..., v)
      0x21, 5,                             // acc = arith
      0x20, 4, 0x21, 4,                    // v = v (mutable local loop-carried)
      0x20, 1, 0x41, ...sleb(1), 0x6b,
      0x22, 1, 0x0d, 0x00,
    0x0b,
    0x20, 3, 0x20, 5, 0xfd, ...uleb(11), 0x04, 0x00, // v128.store(arith_dst, acc)
    0x20, 2, 0x20, 4, 0xfd, ...uleb(11), 0x04, 0x00, // v128.store(raw_dst, v)
    0x20, 4, 0xfd, ...uleb(27), 0x00,                // i32x4.extract_lane 0 (v)
  ])

  // f2: mixed_select(src, cond, raw_dst, arith_dst) -> i32
  // local 4: v, local 5: q, local 6: s
  // q = f32x4.add(f32x4.sqrt(v), v)
  // s = select(v, q, cond)  // cond != 0 -> v, cond == 0 -> q
  // store(arith_dst, q); store(raw_dst, s); return extract_lane 0 (s)
  const f2 = funcBody([[3, V128]], [
    0x20, 0, 0xfd, ...uleb(0), 0x04, 0x00,
    0x21, 4,
    0x20, 4, 0xfd, ...uleb(227),
    0x20, 4, 0xfd, ...uleb(228),
    0x21, 5,
    0x20, 4, 0x20, 5, 0x20, 1, 0x1b, // select(v, q, cond)
    0x21, 6,
    0x20, 3, 0x20, 5, 0xfd, ...uleb(11), 0x04, 0x00,
    0x20, 2, 0x20, 6, 0xfd, ...uleb(11), 0x04, 0x00,
    0x20, 6, 0xfd, ...uleb(27), 0x00,
  ])

  // f3: mixed_block_if(src, cond, raw_dst, arith_dst) -> i32
  // local 4: v, local 5: res
  // res = block (result v128) { if (result v128) (cond) { v } else { f32x4.add(v, v) } }
  // store(arith_dst, f32x4.sqrt(v)); store(raw_dst, res); return extract_lane 0 (res)
  const f3 = funcBody([[2, V128]], [
    0x20, 0, 0xfd, ...uleb(0), 0x04, 0x00,
    0x21, 4,
    0x02, V128, // block (result v128)
      0x20, 1,
      0x04, V128, // if (result v128)
        0x20, 4,
      0x05, // else
        0x20, 4, 0x20, 4, 0xfd, ...uleb(228),
      0x0b,
    0x0b,
    0x21, 5,
    0x20, 3, 0x20, 4, 0xfd, ...uleb(227), 0xfd, ...uleb(11), 0x04, 0x00,
    0x20, 2, 0x20, 5, 0xfd, ...uleb(11), 0x04, 0x00,
    0x20, 5, 0xfd, ...uleb(27), 0x00,
  ])

  // f4: mixed_shuffle_bitselect(src, mask_ptr, raw_dst, arith_dst) -> i32
  // local 4: v, local 5: m, local 6: raw_mix
  // arith = f32x4.add(f32x4.sqrt(v), v) -> store(arith_dst, arith)
  // shuf = i8x16.shuffle [0,1,2,3, 4,5,6,7, 8,9,10,11, 12,13,14,15] (v, v)  // identity shuffle preserving raw bits!
  // raw_mix = v128.bitselect(shuf, arith, m)  // with m = all 1s, selects shuf (exact raw bits of v)
  // store(raw_dst, raw_mix); return extract_lane 0 (raw_mix)
  const identityLanes = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
  const f4 = funcBody([[3, V128]], [
    0x20, 0, 0xfd, ...uleb(0), 0x04, 0x00, // v = v128.load(src)
    0x21, 4,
    0x20, 1, 0xfd, ...uleb(0), 0x04, 0x00, // m = v128.load(mask_ptr)
    0x21, 5,
    0x20, 3,                               // arith_dst
    0x20, 4, 0xfd, ...uleb(227),
    0x20, 4, 0xfd, ...uleb(228),
    0x22, 6,                               // local.tee 6 (arith)
    0xfd, ...uleb(11), 0x04, 0x00,         // store(arith_dst, arith)
    0x20, 4, 0x20, 4, 0xfd, ...uleb(13), ...identityLanes, // i8x16.shuffle(v, v)
    0x20, 6,                               // arith
    0x20, 5,                               // mask
    0xfd, ...uleb(82),                     // v128.bitselect(shuf, arith, mask)
    0x21, 6,
    0x20, 2, 0x20, 6, 0xfd, ...uleb(11), 0x04, 0x00,
    0x20, 6, 0xfd, ...uleb(27), 0x00,
  ])

  // f5: mixed_f64x2(src, raw_dst, arith_dst) -> i64
  // local 3: v
  // store(arith_dst, f64x2.add(f64x2.sqrt(v), v))
  // store(raw_dst, v)
  // return i64x2.extract_lane 0 (v)
  const f5 = funcBody([[1, V128]], [
    0x20, 0, 0xfd, ...uleb(0), 0x04, 0x00,
    0x21, 3,
    0x20, 2,
    0x20, 3, 0xfd, ...uleb(239),           // f64x2.sqrt
    0x20, 3, 0xfd, ...uleb(240),           // f64x2.add
    0xfd, ...uleb(11), 0x04, 0x00,
    0x20, 1, 0x20, 3, 0xfd, ...uleb(11), 0x04, 0x00,
    0x20, 3, 0xfd, ...uleb(29), 0x00,      // i64x2.extract_lane 0
  ])

  const codeSec = sec(10, [...uleb(6), ...f0, ...f1, ...f2, ...f3, ...f4, ...f5])
  return Uint8Array.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, ...typeSec, ...funcSec, ...memSec, ...exportSec, ...codeSec])
}

const F32_PATTERNS = [
  0x7fa00001, // positive sNaN with payload
  0x7f800001, // smallest positive sNaN
  0xffa00001, // negative sNaN with payload
  0x7fc00001, // positive qNaN with payload
  0x80000000, // -0.0
  0x00000000, // +0.0
  0x7f800000, // +Inf
  0xff800000, // -Inf
  0x00000001, // smallest positive subnormal
  0x40800000, // +4.0 (finite, sqrt(4)+4 = 6.0 = 0x40c00000)
]

const F64_PATTERNS = [
  0x7ff0000000000001n, // positive f64 sNaN
  0xfff0000000000001n, // negative f64 sNaN
  0x4022000000000000n, // +9.0 (finite, sqrt(9)+9 = 12.0 = 0x4028000000000000)
]

function collectGeneratedMbt(dir) {
  let text = ''
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name)
    if (entry.isDirectory()) {
      if (entry.name === 'runner' || entry.name === '_build') continue
      text += collectGeneratedMbt(full)
    } else if (entry.name.endsWith('.mbt')) {
      text += '\n' + readFileSync(full, 'utf8')
    }
  }
  return text
}

function parseOutput(stdout) {
  const f32Rows = []
  const f64Rows = []
  for (const line of stdout.trim().split('\n')) {
    if (line.startsWith('F32|')) {
      const parts = line.split('|').slice(1).map((s) => Number(s) >>> 0)
      f32Rows.push(parts)
    } else if (line.startsWith('F64|')) {
      const parts = line.split('|').slice(1).map((s) => BigInt.asUintN(64, BigInt(s)))
      f64Rows.push(parts)
    }
  }
  return { f32Rows, f64Rows }
}

test('P2-02 observable SIMD mixed-use: raw bits + arithmetic stored independently match Wasm on JS and Native without DCE', () => {
  assert.ok(existsSync(CLI), `CLI binary not found at ${CLI}; run moon build --target native --release cmd/main`)
  const work = mkdtempSync(join(tmpdir(), 'unwasm-p22-simd-obs-'))
  try {
    const wasmBytes = buildObservableSimdWasm()
    const wasmPath = join(work, 'simd_obs.wasm')
    const outDir = join(work, 'gen')
    writeFileSync(wasmPath, wasmBytes)

    // 1. Transpile Wasm -> MoonBit with default optimizations (and verify --ssa-simplify=all too)
    const tr = spawnSync(CLI, ['--ssa-simplify=all', wasmPath, outDir, 'p22/simd_obs'], { encoding: 'utf8' })
    assert.equal(tr.status, 0, `transpile failed:\n${tr.stdout}\n${tr.stderr}`)

    // 2. Verify BOTH arithmetic AND raw-observation code survive optimization (not DCE'd)
    const genCode = collectGeneratedMbt(outDir)
    assert.ok(genCode.includes('sqrt'), 'generated MoonBit must retain f32x4/f64x2 sqrt arithmetic after optimization')
    assert.ok(genCode.includes('mixed_shuffle_bitselect'), 'generated MoonBit must contain mixed_shuffle_bitselect')
    assert.ok(genCode.includes('store_i32') || genCode.includes('store_v128') || genCode.includes('store'), 'generated MoonBit must retain memory stores for both raw and arithmetic regions')

    // 3. Build runner exercising all 6 functions, both select cond=0/1 and block/if cond=0/1
    const runnerDir = join(outDir, 'runner')
    mkdirSync(runnerDir, { recursive: true })
    writeFileSync(
      join(runnerDir, 'moon.pkg'),
      `import {\n  "p22/simd_obs/boot",\n}\n\npkgtype(kind: "executable")\n`,
    )

    const f32Lit = F32_PATTERNS.map((u) => `0x${u.toString(16).padStart(8, '0')}U.reinterpret_as_int()`).join(', ')
    const f64Lit = F64_PATTERNS.map((u) => `0x${u.toString(16).padStart(16, '0')}UL.reinterpret_as_int64()`).join(', ')

    writeFileSync(
      join(runnerDir, 'main.mbt'),
      `///|
fn main {
  let m = @boot.Module::new()
  let mem = m.memory()
  // All-1s mask at offset 16 for bitselect
  mem.store_i32(16, -1)
  mem.store_i32(20, -1)
  mem.store_i32(24, -1)
  mem.store_i32(28, -1)
  let patterns : Array[Int] = [${f32Lit}]
  for p in patterns {
    mem.store_i32(0, p)
    mem.store_i32(4, p)
    mem.store_i32(8, p)
    mem.store_i32(12, p)

    // 0: load + sqrt/add -> raw@32, arith@48
    let e0 = m.mixed_load_sqrt_add(0, 32, 48)
    let r0 = mem.load_i32(32)
    let a0 = mem.load_i32(48)

    // 1: mutable local + loop -> raw@64, arith@80
    let e1 = m.mixed_local_loop(0, 3, 64, 80)
    let r1 = mem.load_i32(64)
    let a1 = mem.load_i32(80)

    // 2a: select cond=1 (raw v) -> raw@96, arith@112
    let e2_1 = m.mixed_select(0, 1, 96, 112)
    let r2_1 = mem.load_i32(96)
    let a2_1 = mem.load_i32(112)

    // 2b: select cond=0 (arith q) -> raw@128, arith@144
    let e2_0 = m.mixed_select(0, 0, 128, 144)
    let r2_0 = mem.load_i32(128)
    let a2_0 = mem.load_i32(144)

    // 3a: block/if cond=1 (raw v) -> raw@160, arith@176
    let e3_1 = m.mixed_block_if(0, 1, 160, 176)
    let r3_1 = mem.load_i32(160)
    let a3_1 = mem.load_i32(176)

    // 3b: block/if cond=0 (v+v) -> raw@192, arith@208
    let e3_0 = m.mixed_block_if(0, 0, 192, 208)
    let r3_0 = mem.load_i32(192)
    let a3_0 = mem.load_i32(208)

    // 4: shuffle + bitselect -> raw@224, arith@240
    let e4 = m.mixed_shuffle_bitselect(0, 16, 224, 240)
    let r4 = mem.load_i32(224)
    let a4 = mem.load_i32(240)

    println(
      "F32|\\{p.reinterpret_as_uint()}" +
      "|\\{e0.reinterpret_as_uint()}|\\{r0.reinterpret_as_uint()}|\\{a0.reinterpret_as_uint()}" +
      "|\\{e1.reinterpret_as_uint()}|\\{r1.reinterpret_as_uint()}|\\{a1.reinterpret_as_uint()}" +
      "|\\{e2_1.reinterpret_as_uint()}|\\{r2_1.reinterpret_as_uint()}|\\{a2_1.reinterpret_as_uint()}" +
      "|\\{e2_0.reinterpret_as_uint()}|\\{r2_0.reinterpret_as_uint()}|\\{a2_0.reinterpret_as_uint()}" +
      "|\\{e3_1.reinterpret_as_uint()}|\\{r3_1.reinterpret_as_uint()}|\\{a3_1.reinterpret_as_uint()}" +
      "|\\{e3_0.reinterpret_as_uint()}|\\{r3_0.reinterpret_as_uint()}|\\{a3_0.reinterpret_as_uint()}" +
      "|\\{e4.reinterpret_as_uint()}|\\{r4.reinterpret_as_uint()}|\\{a4.reinterpret_as_uint()}"
    )
  }
  let f64s : Array[Int64] = [${f64Lit}]
  for d in f64s {
    mem.store_i64(256, d)
    mem.store_i64(264, d)
    let e5 = m.mixed_f64x2(256, 272, 288)
    let r5 = mem.load_i64(272)
    let a5 = mem.load_i64(288)
    println("F64|\\{d.reinterpret_as_uint64()}|\\{e5.reinterpret_as_uint64()}|\\{r5.reinterpret_as_uint64()}|\\{a5.reinterpret_as_uint64()}")
  }
}
`,
    )

    // 4. Execute on BOTH MoonBit JS and MoonBit Native
    const jsRun = spawnSync('moon', ['run', '--target', 'js', '--release', 'runner'], { cwd: outDir, encoding: 'utf8' })
    assert.equal(jsRun.status, 0, `moon run --target js failed:\n${jsRun.stdout}\n${jsRun.stderr}`)

    const natRun = spawnSync('moon', ['run', '--target', 'native', '--release', 'runner'], { cwd: outDir, encoding: 'utf8' })
    assert.equal(natRun.status, 0, `moon run --target native failed:\n${natRun.stdout}\n${natRun.stderr}`)

    // 5. Oracle: Native WebAssembly.Instance
    const mod = new WebAssembly.Module(wasmBytes)
    const inst = new WebAssembly.Instance(mod)
    const mv = new DataView(inst.exports.memory.buffer)
    for (let off = 16; off < 32; off += 4) mv.setInt32(off, -1, true)

    const oracleF32 = []
    for (const pat of F32_PATTERNS) {
      for (let off = 0; off < 16; off += 4) mv.setUint32(off, pat, true)
      const e0 = inst.exports.mixed_load_sqrt_add(0, 32, 48) >>> 0
      const r0 = mv.getUint32(32, true) >>> 0
      const a0 = mv.getUint32(48, true) >>> 0

      const e1 = inst.exports.mixed_local_loop(0, 3, 64, 80) >>> 0
      const r1 = mv.getUint32(64, true) >>> 0
      const a1 = mv.getUint32(80, true) >>> 0

      const e2_1 = inst.exports.mixed_select(0, 1, 96, 112) >>> 0
      const r2_1 = mv.getUint32(96, true) >>> 0
      const a2_1 = mv.getUint32(112, true) >>> 0

      const e2_0 = inst.exports.mixed_select(0, 0, 128, 144) >>> 0
      const r2_0 = mv.getUint32(128, true) >>> 0
      const a2_0 = mv.getUint32(144, true) >>> 0

      const e3_1 = inst.exports.mixed_block_if(0, 1, 160, 176) >>> 0
      const r3_1 = mv.getUint32(160, true) >>> 0
      const a3_1 = mv.getUint32(176, true) >>> 0

      const e3_0 = inst.exports.mixed_block_if(0, 0, 192, 208) >>> 0
      const r3_0 = mv.getUint32(192, true) >>> 0
      const a3_0 = mv.getUint32(208, true) >>> 0

      const e4 = inst.exports.mixed_shuffle_bitselect(0, 16, 224, 240) >>> 0
      const r4 = mv.getUint32(224, true) >>> 0
      const a4 = mv.getUint32(240, true) >>> 0

      oracleF32.push([pat >>> 0, e0, r0, a0, e1, r1, a1, e2_1, r2_1, a2_1, e2_0, r2_0, a2_0, e3_1, r3_1, a3_1, e3_0, r3_0, a3_0, e4, r4, a4])
    }

    const oracleF64 = []
    for (const d of F64_PATTERNS) {
      mv.setBigUint64(256, d, true)
      mv.setBigUint64(264, d, true)
      const e5 = BigInt.asUintN(64, inst.exports.mixed_f64x2(256, 272, 288))
      const r5 = mv.getBigUint64(272, true)
      const a5 = mv.getBigUint64(288, true)
      oracleF64.push([d, e5, r5, a5])
    }

    const jsParsed = parseOutput(jsRun.stdout)
    const natParsed = parseOutput(natRun.stdout)

    // Exact indices in each F32 row:
    // Raw-bit exact indices: 0(pat), 1(e0), 2(r0), 4(e1), 5(r1), 7(e2_1), 8(r2_1), 13(e3_1), 14(r3_1), 19(e4), 20(r4)
    // Arithmetic indices (Wasm NaN-aware): 3(a0), 6(a1), 9(a2_1), 10(e2_0), 11(r2_0), 12(a2_0), 15(a3_1), 16(e3_0), 17(r3_0), 18(a3_0), 21(a4)
    const rawIdx = [0, 1, 2, 4, 5, 7, 8, 13, 14, 19, 20]
    const arithIdx = [3, 6, 9, 10, 11, 12, 15, 16, 17, 18, 21]

    for (const [targetName, parsed] of [['JS', jsParsed], ['Native', natParsed]]) {
      assert.equal(parsed.f32Rows.length, oracleF32.length, `${targetName} f32 row count`)
      for (let i = 0; i < oracleF32.length; i++) {
        const exp = oracleF32[i]
        const act = parsed.f32Rows[i]
        const patHex = '0x' + exp[0].toString(16).padStart(8, '0')
        for (const k of rawIdx) {
          assert.equal(act[k], exp[k], `${targetName} raw-bit mismatch at pattern ${patHex} col ${k}`)
        }
        for (const k of arithIdx) {
          assertF32ArithMatch(act[k], exp[k], `${targetName} arith mismatch at pattern ${patHex} col ${k}`)
        }
      }
      assert.equal(parsed.f64Rows.length, oracleF64.length, `${targetName} f64 row count`)
      for (let i = 0; i < oracleF64.length; i++) {
        const [d, e5, r5, a5] = oracleF64[i]
        const [ad, ae5, ar5, aa5] = parsed.f64Rows[i]
        const patHex = '0x' + d.toString(16).padStart(16, '0')
        assert.equal(ad, d, `${targetName} f64 pat ${patHex}`)
        assert.equal(ae5, e5, `${targetName} f64 raw extract ${patHex}`)
        assert.equal(ar5, r5, `${targetName} f64 raw store ${patHex}`)
        assertF64ArithMatch(aa5, a5, `${targetName} f64 arith store ${patHex}`)
      }
    }
  } finally {
    rmSync(work, { recursive: true, force: true })
  }
})
