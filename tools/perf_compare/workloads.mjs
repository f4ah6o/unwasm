// Deterministic, dependency-free Wasm binary generators for Phase 16 benchmarks.
// - core4: byte-identical to original tools/perf_compare/run.mjs
// - K1-K4: SIMD kernels matching docs/simd/s7.md (with boundary/tail test vectors)
import { createHash } from 'node:crypto'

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
    if ((v === 0 && (b & 0x40) === 0) || (v === -1 && (b & 0x40) !== 0)) {
      more = false
    } else {
      b |= 0x80
    }
    out.push(b)
  }
  return out
}

function f32Bytes(v) {
  const buf = Buffer.alloc(4)
  buf.writeFloatLE(v, 0)
  return [...buf]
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

const I32 = 0x7f
const F32 = 0x7d
const V128 = 0x7b
const VOID = 0x40

function funcType(params, results) {
  return [0x60, ...uleb(params.length), ...params, ...uleb(results.length), ...results]
}

function simdOp(opcode) {
  return [0xfd, ...uleb(opcode)]
}

function sha256(buf) {
  return createHash('sha256').update(buf).digest('hex')
}

// ============================================================================
// core4 (frozen byte-identical definitions from tools/perf_compare/run.mjs)
// ============================================================================
const CORE4_OPS = {
  arith: [32, 1, 65, 17, 108, 32, 0, 115],
  branch: [32, 0, 65, 1, 113, 4, 127, 32, 1, 32, 0, 106, 5, 32, 1, 32, 0, 115, 11],
  memory: [65, 0, 32, 1, 32, 0, 106, 54, 2, 0, 65, 0, 40, 2, 0],
  call: [32, 1, 16, 1, 32, 0, 115],
}

export function buildCore4Binary(name) {
  const sec = (id, ...data) => [id, data.length, ...data]
  const check = name === 'memory' ? [65, 0, 40, 2, 0, 32, 1, 71, 4, 64, 0, 11] : []
  const helper = name === 'call'
  const body = [
    1, 1, 127, 3, 64, ...CORE4_OPS[name], 33, 1, 32, 0, 65, 1, 107, 34, 0, 13, 0, 11, ...check, 32, 1, 11,
  ]
  return Buffer.from([
    0, 97, 115, 109, 1, 0, 0, 0,
    ...sec(1, 1, 96, 1, 127, 1, 127),
    ...sec(3, ...(helper ? [2, 0, 0] : [1, 0])),
    ...sec(5, 1, 0, 1),
    ...sec(7, 1, 1, 102, 0, 0),
    ...sec(10, helper ? 2 : 1, body.length, ...body, ...(helper ? [7, 0, 32, 0, 65, 17, 108, 11] : [])),
  ])
}

// ============================================================================
// K1: i32x4.sum (v128.load + i32x4.add + horizontal sum + scalar tail)
// Exports:
//   f(n: i32) -> i32  (fills a[0..n) deterministically at ptr=0, then sums n elems)
//   sum(ptr: i32, n: i32) -> i32  (pure kernel, supports arbitrary/unaligned ptr)
// ============================================================================
export function buildK1Binary() {
  // type 0: (i32) -> i32
  // type 1: (i32, i32) -> i32
  // func 0 (f): local 0=n, 1=i
  const initAndCall = [
    // i = 0; while (i < n) { store_i32(i*4, (i*17 + 3) ^ (i >> 2)); i++ }
    0x41, 0x00, 0x21, 0x01,
    0x02, VOID,
      0x03, VOID,
        0x20, 0x01, 0x20, 0x00, 0x4e, // i >= n (i32.ge_s)
        0x0d, 0x01,
        0x20, 0x01, 0x41, 0x02, 0x74, // i << 2
        0x20, 0x01, 0x41, ...sleb(17), 0x6c, 0x41, 0x03, 0x6a,
        0x20, 0x01, 0x41, 0x02, 0x75, 0x73, // ^ (i >> 2)
        0x36, 0x02, 0x00, // i32.store
        0x20, 0x01, 0x41, 0x01, 0x6a, 0x21, 0x01,
        0x0c, 0x00,
      0x0b,
    0x0b,
    // call sum(0, n)
    0x41, 0x00, 0x20, 0x00, 0x10, 0x01,
  ]

  // func 1 (sum): params 0=ptr, 1=n; locals 2=i(i32), 3=end(i32), 4=res(i32), 5=acc(v128)
  const sumBody = [
    // end = n & ~3
    0x20, 0x01, 0x41, ...sleb(-4), 0x71, 0x21, 0x03,
    // acc = i32x4.splat(0)
    0x41, 0x00, ...simdOp(17), 0x21, 0x05,
    // i = 0; while (i < end) { acc = i32x4.add(acc, v128.load(ptr + i*4)); i += 4 }
    0x02, VOID,
      0x03, VOID,
        0x20, 0x02, 0x20, 0x03, 0x4e,
        0x0d, 0x01,
        0x20, 0x05,
        0x20, 0x00, 0x20, 0x02, 0x41, 0x02, 0x74, 0x6a,
        ...simdOp(0), 0x00, 0x00, // v128.load align=0 (allows unaligned) offset=0
        ...simdOp(174), // i32x4.add
        0x21, 0x05,
        0x20, 0x02, 0x41, 0x04, 0x6a, 0x21, 0x02,
        0x0c, 0x00,
      0x0b,
    0x0b,
    // horizontal sum of acc
    0x20, 0x05, ...simdOp(27), 0x00, // i32x4.extract_lane 0
    0x20, 0x05, ...simdOp(27), 0x01, 0x6a,
    0x20, 0x05, ...simdOp(27), 0x02, 0x6a,
    0x20, 0x05, ...simdOp(27), 0x03, 0x6a,
    0x21, 0x04,
    // scalar tail: while (i < n) { res += load_i32(ptr + i*4); i++ }
    0x02, VOID,
      0x03, VOID,
        0x20, 0x02, 0x20, 0x01, 0x4e,
        0x0d, 0x01,
        0x20, 0x04,
        0x20, 0x00, 0x20, 0x02, 0x41, 0x02, 0x74, 0x6a,
        0x28, 0x00, 0x00, // i32.load align=0
        0x6a, 0x21, 0x04,
        0x20, 0x02, 0x41, 0x01, 0x6a, 0x21, 0x02,
        0x0c, 0x00,
      0x0b,
    0x0b,
    0x20, 0x04,
  ]

  return buildModule({
    types: [funcType([I32], [I32]), funcType([I32, I32], [I32])],
    funcs: [0, 1],
    memories: [[0x00, ...uleb(4)]], // 256 KiB
    exports: [
      [...strBytes('f'), 0x00, ...uleb(0)],
      [...strBytes('sum'), 0x00, ...uleb(1)],
    ],
    bodies: [
      funcBody([[1, I32]], initAndCall),
      funcBody([[3, I32], [1, V128]], sumBody),
    ],
  })
}

// ============================================================================
// K2: f32x4.axpy (out[i] = a[i] * s + b[i], a@0, b@65536, out@131072)
// Exports:
//   f(n: i32) -> i32  (init a,b; run axpy with s=1.5; return bit-exact checksum)
// ============================================================================
export function buildK2Binary() {
  // type 0: (i32) -> i32
  // type 1: (i32, i32, i32, i32, f32) -> ()
  // func 0 (f): param 0=n, local 1=i, local 2=chk
  const fBody = [
    // init a@0 and b@65536
    0x41, 0x00, 0x21, 0x01,
    0x02, VOID,
      0x03, VOID,
        0x20, 0x01, 0x20, 0x00, 0x4e,
        0x0d, 0x01,
        // a[i] = f32.convert_i32_s((i & 255) - 128) * 0.25
        0x20, 0x01, 0x41, 0x02, 0x74,
        0x20, 0x01, 0x41, ...sleb(255), 0x71, 0x41, ...sleb(128), 0x6b, 0xb2,
        0x43, ...f32Bytes(0.25), 0x94,
        0x38, 0x02, 0x00,
        // b[i] = f32.convert_i32_s(((i * 3) & 255) - 128) * 0.5
        0x20, 0x01, 0x41, 0x02, 0x74, 0x41, ...sleb(65536), 0x6a,
        0x20, 0x01, 0x41, 0x03, 0x6c, 0x41, ...sleb(255), 0x71, 0x41, ...sleb(128), 0x6b, 0xb2,
        0x43, ...f32Bytes(0.5), 0x94,
        0x38, 0x02, 0x00,
        0x20, 0x01, 0x41, 0x01, 0x6a, 0x21, 0x01,
        0x0c, 0x00,
      0x0b,
    0x0b,
    // axpy(0, 65536, 131072, n, 1.5)
    0x41, 0x00,
    0x41, ...sleb(65536),
    0x41, ...sleb(131072),
    0x20, 0x00,
    0x43, ...f32Bytes(1.5),
    0x10, 0x01,
    // checksum over out[0..n)
    0x41, 0x00, 0x21, 0x01,
    0x41, 0x00, 0x21, 0x02,
    0x02, VOID,
      0x03, VOID,
        0x20, 0x01, 0x20, 0x00, 0x4e,
        0x0d, 0x01,
        0x20, 0x02, 0x41, ...sleb(31), 0x6c,
        0x20, 0x01, 0x41, 0x02, 0x74, 0x41, ...sleb(131072), 0x6a,
        0x28, 0x02, 0x00, // load raw f32 bits as i32
        0x73, 0x21, 0x02,
        0x20, 0x01, 0x41, 0x01, 0x6a, 0x21, 0x01,
        0x0c, 0x00,
      0x0b,
    0x0b,
    0x20, 0x02,
  ]

  // func 1 (axpy): params 0=a, 1=b, 2=out, 3=n, 4=s(f32); locals 5=i(i32), 6=end(i32), 7=vs(v128)
  const axpyBody = [
    0x20, 0x03, 0x41, ...sleb(-4), 0x71, 0x21, 0x06,
    0x20, 0x04, ...simdOp(19), 0x21, 0x07, // f32x4.splat(s)
    0x02, VOID,
      0x03, VOID,
        0x20, 0x05, 0x20, 0x06, 0x4e,
        0x0d, 0x01,
        // out_addr
        0x20, 0x02, 0x20, 0x05, 0x41, 0x02, 0x74, 0x6a,
        // v128.load(a + i*4) * vs + v128.load(b + i*4)
        0x20, 0x00, 0x20, 0x05, 0x41, 0x02, 0x74, 0x6a, ...simdOp(0), 0x00, 0x00,
        0x20, 0x07,
        ...simdOp(230), // f32x4.mul
        0x20, 0x01, 0x20, 0x05, 0x41, 0x02, 0x74, 0x6a, ...simdOp(0), 0x00, 0x00,
        ...simdOp(228), // f32x4.add
        ...simdOp(11), 0x00, 0x00, // v128.store
        0x20, 0x05, 0x41, 0x04, 0x6a, 0x21, 0x05,
        0x0c, 0x00,
      0x0b,
    0x0b,
    // scalar tail
    0x02, VOID,
      0x03, VOID,
        0x20, 0x05, 0x20, 0x03, 0x4e,
        0x0d, 0x01,
        0x20, 0x02, 0x20, 0x05, 0x41, 0x02, 0x74, 0x6a,
        0x20, 0x00, 0x20, 0x05, 0x41, 0x02, 0x74, 0x6a, 0x2a, 0x00, 0x00,
        0x20, 0x04, 0x94,
        0x20, 0x01, 0x20, 0x05, 0x41, 0x02, 0x74, 0x6a, 0x2a, 0x00, 0x00,
        0x92,
        0x38, 0x00, 0x00,
        0x20, 0x05, 0x41, 0x01, 0x6a, 0x21, 0x05,
        0x0c, 0x00,
      0x0b,
    0x0b,
  ]

  return buildModule({
    types: [funcType([I32], [I32]), funcType([I32, I32, I32, I32, F32], [])],
    funcs: [0, 1],
    memories: [[0x00, ...uleb(4)]], // 256 KiB
    exports: [
      [...strBytes('f'), 0x00, ...uleb(0)],
      [...strBytes('axpy'), 0x00, ...uleb(1)],
    ],
    bodies: [
      funcBody([[2, I32]], fBody),
      funcBody([[2, I32], [1, V128]], axpyBody),
    ],
  })
}

// ============================================================================
// K3: i32x4.dot (signed i16 dot product using i32x4.dot_i16x8_s)
// Exports:
//   f(n: i32) -> i32  (init a@0, b@32768; return dot(0, 32768, n))
// ============================================================================
export function buildK3Binary() {
  // func 0 (f): param 0=n, local 1=i
  const fBody = [
    0x41, 0x00, 0x21, 0x01,
    0x02, VOID,
      0x03, VOID,
        0x20, 0x01, 0x20, 0x00, 0x4e,
        0x0d, 0x01,
        // a[i] = ((i * 13) & 1023) - 512
        0x20, 0x01, 0x41, 0x01, 0x74,
        0x20, 0x01, 0x41, ...sleb(13), 0x6c, 0x41, ...sleb(1023), 0x71, 0x41, ...sleb(512), 0x6b,
        0x3b, 0x01, 0x00, // i32.store16
        // b[i] = ((i * 7 + 5) & 1023) - 512
        0x20, 0x01, 0x41, 0x01, 0x74, 0x41, ...sleb(32768), 0x6a,
        0x20, 0x01, 0x41, 0x07, 0x6c, 0x41, 0x05, 0x6a, 0x41, ...sleb(1023), 0x71, 0x41, ...sleb(512), 0x6b,
        0x3b, 0x01, 0x00,
        0x20, 0x01, 0x41, 0x01, 0x6a, 0x21, 0x01,
        0x0c, 0x00,
      0x0b,
    0x0b,
    0x41, 0x00, 0x41, ...sleb(32768), 0x20, 0x00, 0x10, 0x01,
  ]

  // func 1 (dot): params 0=a, 1=b, 2=n; locals 3=i, 4=end, 5=res, 6=acc(v128)
  const dotBody = [
    0x20, 0x02, 0x41, ...sleb(-8), 0x71, 0x21, 0x04,
    0x41, 0x00, ...simdOp(17), 0x21, 0x06,
    0x02, VOID,
      0x03, VOID,
        0x20, 0x03, 0x20, 0x04, 0x4e,
        0x0d, 0x01,
        0x20, 0x06,
        0x20, 0x00, 0x20, 0x03, 0x41, 0x01, 0x74, 0x6a, ...simdOp(0), 0x00, 0x00,
        0x20, 0x01, 0x20, 0x03, 0x41, 0x01, 0x74, 0x6a, ...simdOp(0), 0x00, 0x00,
        ...simdOp(186), // i32x4.dot_i16x8_s
        ...simdOp(174), // i32x4.add
        0x21, 0x06,
        0x20, 0x03, 0x41, 0x08, 0x6a, 0x21, 0x03,
        0x0c, 0x00,
      0x0b,
    0x0b,
    0x20, 0x06, ...simdOp(27), 0x00,
    0x20, 0x06, ...simdOp(27), 0x01, 0x6a,
    0x20, 0x06, ...simdOp(27), 0x02, 0x6a,
    0x20, 0x06, ...simdOp(27), 0x03, 0x6a,
    0x21, 0x05,
    // scalar tail
    0x02, VOID,
      0x03, VOID,
        0x20, 0x03, 0x20, 0x02, 0x4e,
        0x0d, 0x01,
        0x20, 0x05,
        0x20, 0x00, 0x20, 0x03, 0x41, 0x01, 0x74, 0x6a, 0x2e, 0x00, 0x00, // i32.load16_s
        0x20, 0x01, 0x20, 0x03, 0x41, 0x01, 0x74, 0x6a, 0x2e, 0x00, 0x00,
        0x6c, 0x6a, 0x21, 0x05,
        0x20, 0x03, 0x41, 0x01, 0x6a, 0x21, 0x03,
        0x0c, 0x00,
      0x0b,
    0x0b,
    0x20, 0x05,
  ]

  return buildModule({
    types: [funcType([I32], [I32]), funcType([I32, I32, I32], [I32])],
    funcs: [0, 1],
    memories: [[0x00, ...uleb(2)]], // 128 KiB
    exports: [
      [...strBytes('f'), 0x00, ...uleb(0)],
      [...strBytes('dot'), 0x00, ...uleb(1)],
    ],
    bodies: [
      funcBody([[1, I32]], fBody),
      funcBody([[3, I32], [1, V128]], dotBody),
    ],
  })
}

// ============================================================================
// K4: v128.copy (v128.load + v128.store + byte tail)
// Exports:
//   f(nbytes: i32) -> i32  (init src@0, copy to dst@131072, return checksum)
// ============================================================================
export function buildK4Binary() {
  // func 0 (f): param 0=nbytes, local 1=i, local 2=chk
  const fBody = [
    // seed src@0 with deterministic bytes (stride 1 for small nbytes, or full nbytes)
    0x41, 0x00, 0x21, 0x01,
    0x02, VOID,
      0x03, VOID,
        0x20, 0x01, 0x20, 0x00, 0x4e,
        0x0d, 0x01,
        0x20, 0x01,
        0x20, 0x01, 0x41, ...sleb(37), 0x6c, 0x41, 0x11, 0x6a,
        0x3a, 0x00, 0x00, // i32.store8
        0x20, 0x01, 0x41, 0x01, 0x6a, 0x21, 0x01,
        0x0c, 0x00,
      0x0b,
    0x0b,
    // copy(dst=131072, src=0, nbytes)
    0x41, ...sleb(131072), 0x41, 0x00, 0x20, 0x00, 0x10, 0x01,
    // verify checksum over dst (first, mid, last, and stride-17 bytes)
    0x41, 0x00, 0x21, 0x01,
    0x41, 0x00, 0x21, 0x02,
    0x02, VOID,
      0x03, VOID,
        0x20, 0x01, 0x20, 0x00, 0x4e,
        0x0d, 0x01,
        0x20, 0x02, 0x41, ...sleb(31), 0x6c,
        0x20, 0x01, 0x41, ...sleb(131072), 0x6a, 0x2d, 0x00, 0x00, // i32.load8_u
        0x73, 0x21, 0x02,
        0x20, 0x01, 0x41, 0x01, 0x6a, 0x21, 0x01,
        0x0c, 0x00,
      0x0b,
    0x0b,
    0x20, 0x02,
  ]

  // func 1 (copy): params 0=dst, 1=src, 2=nbytes; locals 3=i, 4=end
  const copyBody = [
    0x20, 0x02, 0x41, ...sleb(-16), 0x71, 0x21, 0x04,
    0x02, VOID,
      0x03, VOID,
        0x20, 0x03, 0x20, 0x04, 0x4e,
        0x0d, 0x01,
        0x20, 0x00, 0x20, 0x03, 0x6a,
        0x20, 0x01, 0x20, 0x03, 0x6a, ...simdOp(0), 0x00, 0x00,
        ...simdOp(11), 0x00, 0x00,
        0x20, 0x03, 0x41, 0x10, 0x6a, 0x21, 0x03,
        0x0c, 0x00,
      0x0b,
    0x0b,
    // byte tail
    0x02, VOID,
      0x03, VOID,
        0x20, 0x03, 0x20, 0x02, 0x4e,
        0x0d, 0x01,
        0x20, 0x00, 0x20, 0x03, 0x6a,
        0x20, 0x01, 0x20, 0x03, 0x6a, 0x2d, 0x00, 0x00,
        0x3a, 0x00, 0x00,
        0x20, 0x03, 0x41, 0x01, 0x6a, 0x21, 0x03,
        0x0c, 0x00,
      0x0b,
    0x0b,
  ]

  return buildModule({
    types: [funcType([I32], [I32]), funcType([I32, I32, I32], [])],
    funcs: [0, 1],
    memories: [[0x00, ...uleb(5)]], // 320 KiB (dst@131072 + up to 131072 B)
    exports: [
      [...strBytes('f'), 0x00, ...uleb(0)],
      [...strBytes('copy'), 0x00, ...uleb(1)],
    ],
    bodies: [
      funcBody([[2, I32]], fBody),
      funcBody([[2, I32]], copyBody),
    ],
  })
}

export function getWorkloads(suite = 'core4') {
  const core4 = ['arith', 'branch', 'memory', 'call'].map((name) => {
    const bytes = buildCore4Binary(name)
    return {
      name,
      suite: 'core4',
      bytes,
      sha256: sha256(bytes),
      verifyArgs: [1, 2, 7, 100],
      benchArg: (iter) => 1_000_000 + iter,
    }
  })

  const simd = [
    {
      name: 'k1_i32x4_sum',
      suite: 'simd',
      bytes: buildK1Binary(),
      verifyArgs: [0, 1, 3, 4, 5, 7, 15, 16, 17, 257],
      benchArg: () => 4096,
      benchLoops: 10,
    },
    {
      name: 'k2_f32x4_axpy',
      suite: 'simd',
      bytes: buildK2Binary(),
      verifyArgs: [0, 1, 3, 4, 5, 15, 16, 17, 257],
      benchArg: () => 4096,
      benchLoops: 5,
    },
    {
      name: 'k3_i32x4_dot',
      suite: 'simd',
      bytes: buildK3Binary(),
      verifyArgs: [0, 1, 7, 8, 9, 15, 16, 17, 257],
      benchArg: () => 4096,
      benchLoops: 10,
    },
    {
      name: 'k4_v128_copy',
      suite: 'simd',
      bytes: buildK4Binary(),
      verifyArgs: [0, 1, 15, 16, 17, 31, 32, 33, 1025],
      benchArg: () => 16384,
      benchLoops: 1,
    },
  ].map((w) => ({ ...w, sha256: sha256(w.bytes) }))

  if (suite === 'core4') return core4
  if (suite === 'simd') return simd
  if (suite === 'all') return [...core4, ...simd]
  throw new Error(`Unknown suite: ${suite} (expected core4 | simd | all)`)
}
