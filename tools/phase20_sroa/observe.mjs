// Observation and comparison primitives for the Phase 20 differential harness.
// Pure helpers are exported so node:test can exercise them without spawning
// wasm tooling.
import { GLOBAL_COUNT, HOST_WRITE_MASK, HOST_XOR } from './generator.mjs'

export function fnv1a32(bytes) {
  let h = 0x811c9dc5
  for (let i = 0; i < bytes.length; i++) {
    h ^= bytes[i]
    h = Math.imul(h, 0x01000193)
  }
  return h >>> 0
}

export function hashMemory(mem) {
  const bytes = mem instanceof Uint8Array ? mem : new Uint8Array(mem)
  return fnv1a32(bytes)
}

export function classifyTrapMessage(message) {
  const msg = String(message ?? '')
  // Generated MoonBit runtime vocabulary (`wasm trap: i32.div_s`, ...). It
  // conflates divide-by-zero and integer overflow for signed division, so both
  // V8 messages and this vocabulary are normalized to the same coarse class
  // `arithmetic`. Memory traps are exact.
  if (/wasm trap: (i32|i64)\.(div_s|div_u|rem_s|rem_u)\b/.test(msg)) return 'arithmetic'
  if (/wasm trap: (i32|i64)\.trunc_/.test(msg)) return 'float_conversion'
  if (/wasm trap: out of bounds memory access/.test(msg)) return 'out_of_bounds'
  if (/wasm trap: unreachable/.test(msg)) return 'unreachable'
  if (/wasm trap:.*(unaligned)/.test(msg)) return 'unaligned_atomic'
  if (/wasm trap:.*(indirect|signature|null function)/.test(msg)) return 'indirect_call'
  if (/out of bounds/i.test(msg)) return 'out_of_bounds'
  if (/divide by zero|division by zero|integer overflow|remainder by zero|remainder by 0|unrepresentable/i.test(msg)) return 'arithmetic'
  if (/unaligned/i.test(msg)) return 'unaligned_atomic'
  if (/unreachable/i.test(msg)) return 'unreachable'
  if (/indirect call|signature mismatch|null function|type mismatch/i.test(msg)) return 'indirect_call'
  return 'other:' + msg
}

export function classifyTrap(e) {
  if (e instanceof WebAssembly.RuntimeError) return classifyTrapMessage(e.message)
  if (e && typeof e.message === 'string' && /wasm trap/i.test(e.message)) return classifyTrapMessage(e.message)
  return 'host_error:' + String(e && e.message ? e.message : e)
}

// The host import's behaviour is duplicated verbatim between the V8 oracle
// (below) and the generated MoonBit runner (runner.mjs). Keep them in sync:
//   calls += 1; argSum += x; mem32[x & HOST_WRITE_MASK] = x*3+1;
//   return (x ^ HOST_XOR) + calls
export function makeHostImport(getMemory) {
  const state = { calls: 0, argSum: 0 }
  const host = (x) => {
    x = x | 0
    state.calls += 1
    state.argSum = (state.argSum + x) | 0
    const mem = getMemory()
    const dv = new DataView(mem.buffer)
    dv.setInt32((x & HOST_WRITE_MASK) >>> 0, (Math.imul(x, 3) + 1) | 0, true)
    return ((x ^ HOST_XOR) + state.calls) | 0
  }
  return { host, state }
}

// Run one call of the original Wasm module in V8 with a fresh instance.
export function runOracle(compiledModule, exportName, args) {
  let mem = null
  const { host, state } = makeHostImport(() => mem)
  let inst
  try {
    inst = new WebAssembly.Instance(compiledModule, { env: { host } })
    mem = inst.exports.memory
  } catch (e) {
    return { error: 'oracle_instantiate:' + String(e && e.message ? e.message : e) }
  }
  const fn = inst.exports[exportName]
  if (typeof fn !== 'function') return { error: 'oracle_missing_export:' + exportName }
  let ret = null
  let trap = null
  try {
    const r = fn(args[0] | 0, args[1] | 0)
    ret = (r | 0) >>> 0
  } catch (e) {
    trap = classifyTrap(e)
  }
  const globals = []
  for (let i = 0; i < GLOBAL_COUNT; i++) globals.push(inst.exports['g' + i].value | 0)
  return {
    trap,
    ret,
    memLen: mem.buffer.byteLength,
    memHash: hashMemory(new Uint8Array(mem.buffer)),
    globals,
    hostCalls: state.calls,
    hostArgSum: state.argSum >>> 0,
  }
}

// Run one call against a generated JS runner module.
export function runCandidate(runner, localIndex, args) {
  let trap = null
  let ret = null
  runner.reset()
  try {
    ret = runner['call_' + localIndex](args[0] | 0, args[1] | 0) >>> 0
  } catch (e) {
    trap = classifyTrap(e)
  }
  // Observe state even after a trap: this is the post-trap memory/global/host
  // state that Wasm semantics allow the host to inspect.
  let memData
  try {
    memData = runner.mem_data()
  } catch (e) {
    return { error: 'candidate_observe:' + String(e && e.message ? e.message : e) }
  }
  const globals = []
  for (let i = 0; i < GLOBAL_COUNT; i++) globals.push(runner.global_get(i) | 0)
  return {
    trap,
    ret,
    memLen: runner.mem_len() | 0,
    memHash: hashMemory(memData),
    globals,
    hostCalls: runner.host_calls() | 0,
    hostArgSum: runner.host_arg_sum() >>> 0,
  }
}

// Compare a backend observation against the oracle. Returns a list of field
// names that differ (empty means identical).
export function diffObservations(expected, got) {
  if (expected.error || got.error) {
    return ['harness_error']
  }
  const diffs = []
  if ((expected.trap || null) !== (got.trap || null)) diffs.push('trap')
  if (expected.trap === null && got.trap === null && expected.ret !== got.ret) diffs.push('return')
  if (expected.memLen !== got.memLen) diffs.push('memLen')
  if (expected.memHash !== got.memHash) diffs.push('memory')
  for (let i = 0; i < GLOBAL_COUNT; i++) {
    if (expected.globals[i] !== got.globals[i]) diffs.push('global' + i)
  }
  if (expected.hostCalls !== got.hostCalls) diffs.push('hostCalls')
  if (expected.hostArgSum !== got.hostArgSum) diffs.push('hostArgSum')
  return diffs
}

export function summarizeObservation(o) {
  if (o.error) return { error: o.error }
  return {
    trap: o.trap,
    ret: o.trap === null ? '0x' + (o.ret >>> 0).toString(16).padStart(8, '0') : null,
    memLen: o.memLen,
    memHash: '0x' + (o.memHash >>> 0).toString(16).padStart(8, '0'),
    globals: o.globals.map((g) => '0x' + (g >>> 0).toString(16).padStart(8, '0')),
    hostCalls: o.hostCalls,
    hostArgSum: '0x' + (o.hostArgSum >>> 0).toString(16).padStart(8, '0'),
  }
}
