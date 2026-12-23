// Deterministic random Wasm generator for the Phase 20 trap-safe SROA
// differential harness.
//
// Every case is a single exported function `fN(p0 i32, p1 i32) -> i32` inside a
// batch module. A case is generated only from (masterSeed, caseId); no global
// RNG state is shared between cases, so a failing case can be regenerated and
// shrunk in isolation.
//
// The generator intentionally emits only constructs whose Wasm semantics are
// fully deterministic (i32/i64 integer ops, memory, mutable globals, imported
// host call, structured control flow, memory.grow/copy/fill). Floating point
// arithmetic and atomics are out of scope for the random grammar and are
// covered by fixed regression tests instead.
//
// The body is a structured statement tree so the shrinker can delete a
// statement (or unwrap a block/if/loop) without breaking Wasm validation.

export const HOST_WRITE_MASK = 0xfff0
export const HOST_XOR = 0x5a5a5a5a
export const GLOBAL_COUNT = 2
export const MEMORY_MIN_PAGES = 1
export const MEMORY_MAX_PAGES = 4
export const LOCAL_COUNT = 4 // $l0..$l3 i32, plus $sp and $c
export const DEFAULT_INPUTS_PER_CASE = 3

// g0 starts at a page-middle value so shadow-stack style `global.get g0`
// frames are in-bounds; g1 starts at a large value so using it directly as an
// address is an OOB trap candidate.
export const FIXED_GLOBALS = [0x8000, -0x0badf00d]
export const FIXED_DATA = Array.from({ length: 48 }, (_, i) => (i * 37 + 11) & 0xff)

export const INTERESTING_INPUTS = [
  0, 1, 2, 3, 4, 7, 8, 12, 16, 32, 64, 255, 256, 0x1000,
  0xfff0, 0xfff4, 0xfff8, 0xfffc, 0xfffe, 0xffff, 0x10000,
  0x10004, 0x1fffc, 0x7ffffff0, 0x7ffffff4, 0x7ffffff8, 0x7ffffffc,
  0x80000000, 0x80000008, 0xfffffffc, 0xfffffffe, 0xffffffff,
  0x5a5a5a5a, 0x12345678, 0x7fff0000, 0x0000ffff,
]

export const MEM_OFFSETS = [
  0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 4, 4, 7, 8, 8, 12, 16, 16, 24, 32, 64,
  0xfff0, 0xfffc, 0xffff, 0x10000, 0x7ffffff0, 0x7ffffff8, 0xfffffffc,
  0x80000000, 0xffffffff,
]

const I32_LOAD_KINDS = ['i32.load', 'i32.load8_s', 'i32.load8_u', 'i32.load16_s', 'i32.load16_u']
const I64_LOAD_KINDS = ['i64.load', 'i64.load8_s', 'i64.load8_u', 'i64.load16_s', 'i64.load16_u', 'i64.load32_s', 'i64.load32_u']
const I32_STORE_KINDS = ['i32.store', 'i32.store8', 'i32.store16']
const I64_STORE_KINDS = ['i64.store', 'i64.store8', 'i64.store16', 'i64.store32']
const I32_BINOPS = ['add', 'sub', 'mul', 'and', 'or', 'xor', 'shl', 'shr_s', 'shr_u', 'rotl', 'rotr']
const I32_CMPOPS = ['eq', 'ne', 'lt_s', 'lt_u', 'gt_s', 'gt_u', 'le_s', 'le_u', 'ge_s', 'ge_u']
const ADDR_MASKS = [0xfff0, 0xfff8, 0xfffc, 0x7ff0, 0x7ff8, 0xffff, 0x1fff0, 0x7ffffff0]
const SMALL_DELTAS = [-16, -8, -4, -1, 0, 1, 4, 8, 12, 16, 0x7ffffff0, 0x7ffffffc, 0xfffffffc]

// splitmix64 as a BigInt-free 32-bit mixer (xorshift + multiply).
export function makeRng(seed) {
  let s = (seed >>> 0) || 0x9e3779b9
  return {
    nextU32() {
      s ^= s << 13
      s >>>= 0
      s ^= s >>> 17
      s ^= s << 5
      s >>>= 0
      return s
    },
    int(n) {
      return this.nextU32() % n
    },
    pick(arr) {
      return arr[this.int(arr.length)]
    },
    chance(p) {
      return this.int(1000) < Math.round(p * 1000)
    },
  }
}

export function mixSeed(masterSeed, caseId) {
  let h = (masterSeed >>> 0) ^ 0x9e3779b9
  h = Math.imul(h ^ (caseId + 0x7f4a7c15), 0x85ebca6b) >>> 0
  h ^= h >>> 13
  h = Math.imul(h, 0xc2b2ae35) >>> 0
  h ^= h >>> 16
  return h >>> 0
}

export function toSigned32(v) {
  return v | 0
}

export function hex32(v) {
  return '0x' + (v >>> 0).toString(16).padStart(8, '0')
}

// ---------------------------------------------------------------------------
// Input vectors
// ---------------------------------------------------------------------------

export function generateInputs(caseId, rng, count = DEFAULT_INPUTS_PER_CASE) {
  const inputs = []
  // First vector is always boundary-biased: small / page-edge / wrap values.
  const a0 = rng.pick(INTERESTING_INPUTS)
  const b0 = rng.pick(INTERESTING_INPUTS)
  inputs.push([a0, b0])
  for (let i = 1; i < count; i++) {
    if (rng.chance(0.55)) {
      inputs.push([rng.pick(INTERESTING_INPUTS), rng.pick(INTERESTING_INPUTS)])
    } else {
      inputs.push([rng.nextU32(), rng.nextU32()])
    }
  }
  // Occasionally include the canonical wrap pair (p, 0) and (p, 1).
  if (rng.chance(0.12)) inputs.push([0, 0])
  if (rng.chance(0.12)) inputs.push([1, 0])
  return inputs
}

// ---------------------------------------------------------------------------
// Expressions (rendered as folded WAT strings)
// ---------------------------------------------------------------------------

function atomI32(rng, ctx) {
  const r = rng.int(10)
  if (r < 3) return `(i32.const ${toSigned32(rng.pick([0, 1, 2, 3, 4, 7, 8, 12, 16, 255, 256, 0x7ffffff0, 0xfffffffc, rng.nextU32()]))})`
  if (r < 5) return `(local.get $p${rng.int(2)})`
  if (r < 8) return `(local.get $l${rng.int(LOCAL_COUNT)})`
  if (r < 9) return `(local.get $sp)`
  return `(global.get $g${rng.int(GLOBAL_COUNT)})`
}

function genI32Expr(rng, ctx, depth) {
  if (depth <= 0) return atomI32(rng, ctx)
  const r = rng.int(100)
  if (r < 22) return atomI32(rng, ctx)
  if (r < 40) {
    const op = rng.pick(I32_BINOPS)
    return `(i32.${op} ${genI32Expr(rng, ctx, depth - 1)} ${genI32Expr(rng, ctx, depth - 1)})`
  }
  if (r < 50) {
    const op = rng.pick(I32_CMPOPS)
    return `(i32.${op} ${genI32Expr(rng, ctx, depth - 1)} ${genI32Expr(rng, ctx, depth - 1)})`
  }
  if (r < 62) {
    const off = rng.pick(MEM_OFFSETS)
    const kind = rng.pick(I32_LOAD_KINDS)
    return `(${kind} offset=${off} ${genAddr(rng, ctx, depth - 1)})`
  }
  if (r < 68) {
    const off = rng.pick(MEM_OFFSETS)
    const kind = rng.pick(I64_LOAD_KINDS)
    return `(i32.wrap_i64 (${kind} offset=${off} ${genAddr(rng, ctx, depth - 1)}))`
  }
  if (r < 76) {
    return `(select ${genI32Expr(rng, ctx, depth - 1)} ${genI32Expr(rng, ctx, depth - 1)} ${genI32Expr(rng, ctx, depth - 1)})`
  }
  if (r < 82) {
    // Potentially trapping integer ops; keep them as sub-expressions so a trap
    // can happen mid-statement and expose trap-time memory.
    const op = rng.pick(['div_s', 'div_u', 'rem_s', 'rem_u'])
    return `(i32.${op} ${genI32Expr(rng, ctx, depth - 1)} ${genI32Expr(rng, ctx, depth - 1)})`
  }
  if (r < 88) {
    return `(i32.wrap_i64 (i64.extend_i32_s ${genI32Expr(rng, ctx, depth - 1)}))`
  }
  if (r < 94) {
    return `(i32.clz ${genI32Expr(rng, ctx, depth - 1)})`
  }
  return `(i32.eqz ${genI32Expr(rng, ctx, depth - 1)})`
}

function genI64Expr(rng, ctx, depth) {
  const r = rng.int(100)
  if (depth <= 0 || r < 35) {
    const rr = rng.int(10)
    if (rr < 5) return `(i64.const ${rng.pick([0n, 1n, -1n, 0x7fffffffn, -0x80000000n, 0x123456789abcdefn, BigInt(rng.nextU32())])})`
    if (rr < 8) return `(i64.extend_i32_s ${genI32Expr(rng, ctx, 0)})`
    return `(i64.extend_i32_u ${genI32Expr(rng, ctx, 0)})`
  }
  if (r < 55) {
    const op = rng.pick(['add', 'sub', 'mul', 'and', 'or', 'xor', 'shl', 'shr_s', 'shr_u'])
    return `(i64.${op} ${genI64Expr(rng, ctx, depth - 1)} ${genI64Expr(rng, ctx, depth - 1)})`
  }
  if (r < 78) {
    const off = rng.pick(MEM_OFFSETS)
    const kind = rng.pick(I64_LOAD_KINDS)
    return `(${kind} offset=${off} ${genAddr(rng, ctx, depth - 1)})`
  }
  if (r < 90) {
    const op = rng.pick(['div_s', 'div_u', 'rem_s', 'rem_u'])
    return `(i64.${op} ${genI64Expr(rng, ctx, depth - 1)} ${genI64Expr(rng, ctx, depth - 1)})`
  }
  return `(i64.extend_i32_s ${genI32Expr(rng, ctx, depth - 1)})`
}

// Address expressions are the heart of the alias/wrap generator. They mix
// same-base accesses, masked (range-provable) frame bases, pointer deltas and
// arbitrary locals.
function genAddr(rng, ctx, depth) {
  const r = rng.int(100)
  if (depth <= 0 || r < 18) {
    const rr = rng.int(10)
    if (rr < 3) return '(local.get $p0)'
    if (rr < 5) return '(local.get $p1)'
    if (rr < 7) return '(local.get $sp)'
    if (rr < 9) return `(local.get $l${rng.int(LOCAL_COUNT)})`
    return `(global.get $g${rng.int(GLOBAL_COUNT)})`
  }
  if (r < 38) {
    // Masked base: range analysis can bound umax and prove BCE no-wrap.
    return `(i32.and ${genAddr(rng, ctx, depth - 1)} (i32.const ${rng.pick(ADDR_MASKS)}))`
  }
  if (r < 58) {
    // Pointer arithmetic delta: i32.add wraps mod 2^32; memarg.offset does NOT.
    return `(i32.add ${genAddr(rng, ctx, depth - 1)} (i32.const ${rng.pick(SMALL_DELTAS)}))`
  }
  if (r < 68) {
    return `(i32.sub ${genAddr(rng, ctx, depth - 1)} (i32.const ${rng.pick([1, 2, 4, 8, 16, 0xfffffffc])}))`
  }
  if (r < 78) {
    return `(i32.xor ${genAddr(rng, ctx, depth - 1)} (i32.const ${rng.pick([0, 1, 2, 4, 8, 16, 0x10, 0xfffffff0, rng.nextU32()])}))`
  }
  if (r < 88) {
    return `(i32.or ${genAddr(rng, ctx, depth - 1)} (i32.const ${rng.pick([0, 1, 2, 4, 8, 0x100, 0xfffc])}))`
  }
  return genI32Expr(rng, ctx, depth - 1)
}

// ---------------------------------------------------------------------------
// Statements
// ---------------------------------------------------------------------------

let labelSeq = 0

function stmtSimple(wat, kind) {
  return { kind: 'simple', wat, sub: kind || 'simple' }
}

function genAddrForMem(rng, ctx) {
  // Bias towards frame-pointer style slots and the exact same address shape so
  // store->load forwarding / store elimination opportunities are frequent.
  const r = rng.int(100)
  if (r < 30) {
    const delta = rng.pick([0, 0, 0, 4, 8, 12, 16, 24, 32, -4, -8])
    if (delta === 0) return '(local.get $sp)'
    return `(i32.add (local.get $sp) (i32.const ${delta}))`
  }
  if (r < 45) return '(local.get $p0)'
  if (r < 55) return '(local.get $p1)'
  return genAddr(rng, ctx, 2)
}

function genStoreStmt(rng, ctx) {
  const off = rng.chance(0.5) ? 0 : rng.pick(MEM_OFFSETS)
  const addr = genAddrForMem(rng, ctx)
  if (rng.chance(0.72)) {
    const kind = rng.pick(I32_STORE_KINDS)
    const val = genI32Expr(rng, ctx, rng.int(3) + 1)
    return stmtSimple(`(${kind} offset=${off} ${addr} ${val})`, 'store')
  }
  const kind = rng.pick(I64_STORE_KINDS)
  const val = genI64Expr(rng, ctx, rng.int(2) + 1)
  return stmtSimple(`(${kind} offset=${off} ${addr} ${val})`, 'store')
}

function genLoadStmt(rng, ctx) {
  const off = rng.chance(0.5) ? 0 : rng.pick(MEM_OFFSETS)
  const addr = genAddrForMem(rng, ctx)
  const dst = `$l${rng.int(LOCAL_COUNT)}`
  if (rng.chance(0.72)) {
    const kind = rng.pick(I32_LOAD_KINDS)
    return stmtSimple(`(local.set ${dst} (${kind} offset=${off} ${addr}))`, 'load')
  }
  const kind = rng.pick(I64_LOAD_KINDS)
  return stmtSimple(`(local.set ${dst} (i32.wrap_i64 (${kind} offset=${off} ${addr})))`, 'load')
}

function genLocalSetStmt(rng, ctx) {
  const dst = `$l${rng.int(LOCAL_COUNT)}`
  if (rng.chance(0.82)) {
    return stmtSimple(`(local.set ${dst} ${genI32Expr(rng, ctx, rng.int(3) + 1)})`, 'local')
  }
  return stmtSimple(`(local.set ${dst} (i32.wrap_i64 ${genI64Expr(rng, ctx, rng.int(2) + 1)}))`, 'local')
}

function genGlobalSetStmt(rng, ctx) {
  return stmtSimple(`(global.set $g${rng.int(GLOBAL_COUNT)} ${genI32Expr(rng, ctx, rng.int(3) + 1)})`, 'global')
}

function genHostStmt(rng, ctx) {
  const arg = genI32Expr(rng, ctx, rng.int(2) + 1)
  if (rng.chance(0.6)) {
    return stmtSimple(`(local.set $l${rng.int(LOCAL_COUNT)} (call $host ${arg}))`, 'host')
  }
  return stmtSimple(`(drop (call $host ${arg}))`, 'host')
}

function genGrowStmt(rng, ctx) {
  const delta = rng.pick([0, 1, 1, 2, 3, 4, -1])
  return stmtSimple(`(drop (memory.grow (i32.const ${delta})))`, 'grow')
}

function genBulkStmt(rng, ctx) {
  if (rng.chance(0.5)) {
    const dst = rng.pick([0, 4, 16, 0x100, 0xfff0, 0x10000, 0xffff, 0xfffffffc])
    const val = rng.pick([0, 0x55, 0xff])
    const len = rng.pick([0, 1, 4, 8, 16, 32, 0x10000, 0x10004])
    return stmtSimple(`(memory.fill (i32.const ${dst}) (i32.const ${val}) (i32.const ${len}))`, 'bulk')
  }
  const dst = rng.pick([0, 4, 16, 0x100, 0xfff0, 0x10000])
  const src = rng.pick([0, 4, 16, 0x100, 0xfff0])
  const len = rng.pick([0, 1, 4, 8, 16, 0x10000])
  return stmtSimple(`(memory.copy (i32.const ${dst}) (i32.const ${src}) (i32.const ${len}))`, 'bulk')
}

function genTrapStmt(rng, ctx) {
  const r = rng.int(10)
  if (r < 4) return stmtSimple('(unreachable)', 'trap')
  if (r < 7) {
    const op = rng.pick(['div_s', 'div_u', 'rem_s', 'rem_u'])
    return stmtSimple(`(drop (i32.${op} ${genI32Expr(rng, ctx, 2)} ${genI32Expr(rng, ctx, 1)}))`, 'trap')
  }
  return stmtSimple(`(drop (i64.rem_s ${genI64Expr(rng, ctx, 1)} ${genI64Expr(rng, ctx, 1)}))`, 'trap')
}

function genIfStmt(rng, ctx, depth, count) {
  const cond = genI32Expr(rng, ctx, rng.int(2) + 1)
  const thenStmts = genStmtList(rng, ctx, depth - 1, rng.int(Math.max(1, count)) + 1, true)
  const elseStmts = rng.chance(0.7)
    ? genStmtList(rng, ctx, depth - 1, rng.int(Math.max(1, count)) + 1, true)
    : []
  return { kind: 'if', cond, then: thenStmts, else: elseStmts }
}

function genBlockStmt(rng, ctx, depth, count) {
  const label = `$b${labelSeq++}`
  const before = genStmtList(rng, ctx, depth - 1, rng.int(Math.max(1, count)) + 1, true)
  const after = genStmtList(rng, ctx, depth - 1, rng.int(Math.max(1, count)) + 1, true)
  const cond = genI32Expr(rng, ctx, rng.int(2) + 1)
  return { kind: 'block', label, before, cond, after }
}

function genLoopStmt(rng, ctx, depth, count) {
  const label = `$L${labelSeq++}`
  const trips = rng.pick([1, 2, 3, 4])
  const body = genStmtList(rng, ctx, depth - 1, rng.int(Math.max(1, count)) + 1, true, true)
  return { kind: 'loop', label, trips, body }
}

function genStmtList(rng, ctx, depth, count, allowControl, inLoop = false) {
  const out = []
  for (let i = 0; i < count; i++) {
    const r = rng.int(100)
    if (r < 24) out.push(genStoreStmt(rng, ctx))
    else if (r < 44) out.push(genLoadStmt(rng, ctx))
    else if (r < 60) out.push(genLocalSetStmt(rng, ctx))
    else if (r < 67) out.push(genGlobalSetStmt(rng, ctx))
    else if (r < 74) out.push(genHostStmt(rng, ctx))
    else if (r < 78) out.push(genGrowStmt(rng, ctx))
    else if (r < 82) out.push(genBulkStmt(rng, ctx))
    else if (r < 86) out.push(genTrapStmt(rng, ctx))
    else if (allowControl && depth > 0 && r < 91) out.push(genIfStmt(rng, ctx, depth, count))
    else if (allowControl && depth > 0 && !inLoop && r < 95) out.push(genBlockStmt(rng, ctx, depth, count))
    else if (allowControl && depth > 0 && !inLoop && r < 98) out.push(genLoopStmt(rng, ctx, depth, count))
    else out.push(genLocalSetStmt(rng, ctx))
  }
  return out
}

// Frame-pointer prologue: $sp = (p0 | p1) & mask so range analysis can bound it.
function genPrologue(rng, ctx) {
  const mask = rng.pick([0xfff0, 0xfff8, 0xfffc, 0x7ff0, 0x7ff8, 0xfff0, 0xfffc, 0xffff])
  const useP1 = rng.chance(0.35)
  return [
    stmtSimple(`(local.set $sp (i32.and (local.get $p${useP1 ? 1 : 0}) (i32.const ${mask})))`, 'prologue'),
    stmtSimple(`(local.set $l0 (i32.const ${toSigned32(rng.nextU32())}))`, 'prologue'),
    stmtSimple(`(local.set $l1 ${genI32Expr(rng, ctx, 1)})`, 'prologue'),
  ]
}

function genReturnExpr(rng, ctx) {
  const r = rng.int(10)
  if (r < 3) {
    return `(i32.add (local.get $l0) (local.get $l1))`
  }
  if (r < 5) {
    return `(i32.xor (local.get $l0) (i32.mul (local.get $l1) (i32.const 31)))`
  }
  if (r < 7) {
    return `(i32.add (local.get $l${rng.int(LOCAL_COUNT)}) (global.get $g${rng.int(GLOBAL_COUNT)}))`
  }
  if (r < 9) {
    return `(i32.add (local.get $sp) (local.get $l0))`
  }
  return genI32Expr(rng, ctx, 2)
}

// Deliberate adjacent store->load pairs whose (i32.add const displacement) and
// (memarg.offset) cancel modulo 2^32. A compiler that folds the i32.add wrap
// together with the non-wrapping memarg.offset will consider the two effective
// addresses equal and may forward / eliminate the load, even though the second
// access can trap (effective address >= 2^32) or read a different byte. These
// are exactly the shapes of the PR #98 alias-mem counterexamples.
const WRAP_ALIAS_PAIRS = [
  { sAddr: '(local.get $p0)', sOff: 0, lAddr: '(i32.add (local.get $p0) (i32.const -1))', lOff: 1 },
  { sAddr: '(i32.add (local.get $p0) (i32.const -1))', sOff: 1, lAddr: '(local.get $p0)', lOff: 0 },
  { sAddr: '(local.get $p0)', sOff: 0, lAddr: '(i32.add (local.get $p0) (i32.const -4))', lOff: 4 },
  { sAddr: '(i32.add (local.get $p0) (i32.const -4))', sOff: 4, lAddr: '(local.get $p0)', lOff: 0 },
  { sAddr: '(local.get $p0)', sOff: 0, lAddr: '(i32.add (local.get $p0) (i32.const 1))', lOff: 0xffffffff },
  { sAddr: '(i32.add (local.get $p0) (i32.const 1))', sOff: 0xffffffff, lAddr: '(local.get $p0)', lOff: 0 },
  { sAddr: '(local.get $p0)', sOff: 0, lAddr: '(i32.add (local.get $p0) (i32.const -2147483648))', lOff: 0x80000000 },
  { sAddr: '(local.get $p1)', sOff: 0, lAddr: '(i32.add (local.get $p1) (i32.const -8))', lOff: 8 },
  { sAddr: '(local.get $p0)', sOff: 0, lAddr: '(local.get $p0)', lOff: 0 },
  { sAddr: '(local.get $sp)', sOff: 0, lAddr: '(local.get $sp)', lOff: 0 },
  { sAddr: '(i32.add (local.get $sp) (i32.const 4))', sOff: 0, lAddr: '(i32.add (local.get $sp) (i32.const 4))', lOff: 0 },
]

function genWrapAliasPair(rng, ctx) {
  const p = rng.pick(WRAP_ALIAS_PAIRS)
  const full = rng.chance(0.75)
  if (full) {
    const val = genI32Expr(rng, ctx, rng.int(2) + 1)
    return [
      stmtSimple(`(i32.store offset=${p.sOff} ${p.sAddr} ${val})`, 'store'),
      stmtSimple(`(local.set $l${rng.int(LOCAL_COUNT)} (i32.load offset=${p.lOff} ${p.lAddr}))`, 'load'),
    ]
  }
  // Sub-width stores must never be forwarded into a full-width load.
  return [
    stmtSimple(`(i32.store8 offset=${p.sOff} ${p.sAddr} ${genI32Expr(rng, ctx, 1)})`, 'store'),
    stmtSimple(`(local.set $l${rng.int(LOCAL_COUNT)} (i32.load offset=${p.lOff} ${p.lAddr}))`, 'load'),
  ]
}

// Shadow-stack style: write a slot, observe/trap in between (OOB load), then
// overwrite the slot. The first store is visible in memory if the load traps,
// so deleting it changes post-trap observable memory.
function genFrameTrapPattern(rng, ctx) {
  const off = rng.pick([0, 4, 8, 12])
  const addr = off === 0 ? '(local.get $sp)' : `(i32.add (local.get $sp) (i32.const ${off}))`
  const trapOff = rng.pick([0x10000, 0x1fff0, 0x7ffffff0, 0xffffffff])
  const out = [
    stmtSimple(`(i32.store offset=0 ${addr} ${genI32Expr(rng, ctx, 2)})`, 'store'),
  ]
  if (rng.chance(0.5)) {
    out.push(stmtSimple(`(local.set $l${rng.int(LOCAL_COUNT)} (i32.load offset=${trapOff} ${addr}))`, 'load'))
  } else {
    out.push(stmtSimple(`(local.set $l${rng.int(LOCAL_COUNT)} (i32.load offset=0 (i32.add ${addr} (i32.const 65536))))`, 'load'))
  }
  if (rng.chance(0.5)) {
    out.push(stmtSimple(`(drop (call $host ${genI32Expr(rng, ctx, 1)}))`, 'host'))
  }
  out.push(stmtSimple(`(i32.store offset=0 ${addr} ${genI32Expr(rng, ctx, 2)})`, 'store'))
  if (rng.chance(0.5)) {
    out.push(stmtSimple(`(local.set $l${rng.int(LOCAL_COUNT)} (i32.load offset=0 ${addr}))`, 'load'))
  }
  return out
}

// Shadow-stack prologue in the shape PR #98 stack-sroa recognizes: the old
// value of the SP global is captured with local.tee inside the RMW update, so
// `$sp` is the frame base derived from `global.get g0`.
function shadowStackPrologue() {
  return [
    stmtSimple('(global.set $g0 (i32.add (local.tee $sp (global.get $g0)) (i32.const 16)))', 'prologue'),
  ]
}

// Three stores to the same frame slot with an OOB load between store 2 and
// store 3. If a SROA pass deletes the middle store (as PR #98 stack-sroa did),
// post-trap memory at the slot changes from B to A.
function genShadowStackTrap(rng, ctx) {
  const off = rng.pick([0, 4, 8, 12])
  const addr = off === 0 ? '(local.get $sp)' : `(i32.add (local.get $sp) (i32.const ${off}))`
  const a = genI32Expr(rng, ctx, 1)
  const b = genI32Expr(rng, ctx, 1)
  const c = genI32Expr(rng, ctx, 1)
  const out = [
    stmtSimple('(i32.store offset=0 ' + addr + ' ' + a + ')'),
    stmtSimple('(i32.store offset=0 ' + addr + ' ' + b + ')'),
  ]
  const trapKind = rng.int(3)
  if (trapKind === 0) {
    out.push(stmtSimple(`(local.set $l0 (i32.load offset=65536 ${addr}))`, 'load'))
  } else if (trapKind === 1) {
    out.push(stmtSimple(`(local.set $l0 (i32.load offset=0 (i32.add ${addr} (i32.const 65536))))`, 'load'))
  } else {
    out.push(stmtSimple(`(drop (call $host ${genI32Expr(rng, ctx, 1)}))`, 'host'))
    out.push(stmtSimple(`(local.set $l0 (i32.load offset=0 (i32.add ${addr} (i32.const 131072))))`, 'load'))
  }
  out.push(stmtSimple('(i32.store offset=0 ' + addr + ' ' + c + ')'))
  if (rng.chance(0.6)) {
    out.push(stmtSimple(`(local.set $l1 (i32.load offset=0 ${addr}))`, 'load'))
  }
  return out
}

// ---------------------------------------------------------------------------
// Case + batch construction
// ---------------------------------------------------------------------------

export function generateCase(masterSeed, caseId) {
  const rng = makeRng(mixSeed(masterSeed, caseId))
  labelSeq = 0
  const ctx = { caseId }
  // The module layout (globals/data) is shared by every case in a batch, so it
  // is fixed rather than derived from the per-case RNG.
  const globals = [...FIXED_GLOBALS]
  const data = [...FIXED_DATA]
  const inputs = generateInputs(caseId, rng)
  const prologue = genPrologue(rng, ctx)
  const stmtCount = 8 + rng.int(20)
  const stmts = genStmtList(rng, ctx, 2, stmtCount, true)
  // Some cases use a shadow-stack frame rooted at the SP global instead of a
  // masked parameter, so frame-slot promotion patterns are exercised too.
  if (rng.chance(0.4)) {
    prologue.push(...shadowStackPrologue())
    stmts.unshift(...genShadowStackTrap(rng, ctx))
  }
  // Deliberate alias / trap / frame patterns interleaved with random code.
  const extra = []
  if (rng.chance(0.55)) extra.push(...genWrapAliasPair(rng, ctx))
  if (rng.chance(0.45)) extra.push(...genFrameTrapPattern(rng, ctx))
  if (rng.chance(0.35)) extra.push(...genWrapAliasPair(rng, ctx))
  if (rng.chance(0.30)) extra.push(...genFrameTrapPattern(rng, ctx))
  // Insert extra patterns at the front or between random statements.
  if (extra.length > 0) {
    const at = rng.int(Math.min(stmts.length, 6) + 1)
    stmts.splice(at, 0, ...extra)
  }
  // Deliberate adjacent store->load pairs (same / near address) and a
  // partial-overlap pair, so forwarding / elimination candidates are common.
  if (rng.chance(0.5)) {
    const delta = rng.pick([0, 4, 8, 12])
    const off = rng.chance(0.5) ? 0 : rng.pick([0, 1, 2, 4, 8])
    const addr = delta === 0 ? '(local.get $sp)' : `(i32.add (local.get $sp) (i32.const ${delta}))`
    stmts.unshift(
      stmtSimple(`(i32.store offset=${off} ${addr} ${genI32Expr(rng, ctx, 2)})`, 'store'),
      stmtSimple(`(local.set $l2 (i32.load offset=${off} ${addr}))`, 'load'),
    )
  }
  if (rng.chance(0.35)) {
    stmts.unshift(
      stmtSimple(`(i32.store8 offset=0 (local.get $sp) ${genI32Expr(rng, ctx, 1)})`, 'store'),
      stmtSimple(`(local.set $l3 (i32.load16_u offset=0 (local.get $sp)))`, 'load'),
    )
  }
  const ret = genReturnExpr(rng, ctx)
  return { caseId, seed: mixSeed(masterSeed, caseId), globals, data, prologue, stmts, ret, inputs }
}

export function escapeWatString(bytes) {
  let s = ''
  for (const b of bytes) s += '\\' + b.toString(16).padStart(2, '0')
  return s
}

export function renderStmt(s) {
  switch (s.kind) {
    case 'simple':
      return [s.wat]
    case 'if': {
      const lines = [`(if ${s.cond}`, '  (then', ...s.then.flatMap((x) => renderStmt(x).map((l) => '    ' + l)), '  )']
      if (s.else.length > 0) {
        lines.push('  (else', ...s.else.flatMap((x) => renderStmt(x).map((l) => '    ' + l)), '  )')
      }
      lines.push(')')
      return lines
    }
    case 'block':
      return [
        `(block ${s.label}`,
        ...s.before.flatMap((x) => renderStmt(x).map((l) => '  ' + l)),
        `  (br_if ${s.label} ${s.cond})`,
        ...s.after.flatMap((x) => renderStmt(x).map((l) => '  ' + l)),
        ')',
      ]
    case 'loop':
      return [
        `(local.set $c (i32.const ${s.trips}))`,
        `(loop ${s.label}`,
        '  (local.set $c (i32.sub (local.get $c) (i32.const 1)))',
        ...s.body.flatMap((x) => renderStmt(x).map((l) => '  ' + l)),
        `  (br_if ${s.label} (i32.ne (local.get $c) (i32.const 0)))`,
        ')',
      ]
    default:
      throw new Error('unknown stmt kind ' + s.kind)
  }
}

export function renderFuncBody(c) {
  const lines = []
  for (const s of c.prologue) lines.push(...renderStmt(s))
  for (const s of c.stmts) lines.push(...renderStmt(s))
  lines.push(c.ret)
  return lines
}

export function renderModule({ cases, globals, data }) {
  const lines = [
    '(module',
    '  (import "env" "host" (func $host (param i32) (result i32)))',
    `  (memory ${MEMORY_MIN_PAGES} ${MEMORY_MAX_PAGES})`,
    '  (export "memory" (memory 0))',
  ]
  for (let i = 0; i < GLOBAL_COUNT; i++) {
    lines.push(`  (global $g${i} (mut i32) (i32.const ${globals[i]}))`)
    lines.push(`  (export "g${i}" (global $g${i}))`)
  }
  lines.push(`  (data (i32.const 0) "${escapeWatString(data)}")`)
  for (let fi = 0; fi < cases.length; fi++) {
    const c = cases[fi]
    lines.push(`  (func $f${fi} (export "f${fi}") (param $p0 i32) (param $p1 i32) (result i32)`)
    lines.push('    (local $l0 i32) (local $l1 i32) (local $l2 i32) (local $l3 i32) (local $sp i32) (local $c i32)')
    for (const l of renderFuncBody(c)) lines.push('    ' + l)
    lines.push('  )')
  }
  lines.push(')')
  return lines.join('\n') + '\n'
}

// A batch shares one memory/global/data layout but every case carries its own
// globals and data in the spec; for the batch module we use case 0's layout and
// each function body is independent of the layout values (they only appear as
// initial globals/data). For per-case oracle replay we rebuild a single-case
// module with that case's layout.
export function generateBatch(masterSeed, batchIndex, batchSize, totalCases) {
  const start = batchIndex * batchSize
  const count = Math.max(0, Math.min(batchSize, totalCases - start))
  const cases = []
  for (let i = 0; i < count; i++) cases.push(generateCase(masterSeed, start + i))
  return { batchIndex, start, cases, globals: [...FIXED_GLOBALS], data: [...FIXED_DATA] }
}

export function renderCaseModule(masterSeed, caseId) {
  const c = generateCase(masterSeed, caseId)
  return { case: c, wat: renderModule({ cases: [c], globals: c.globals, data: c.data }) }
}
