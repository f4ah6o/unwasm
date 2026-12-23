// Unit tests for the Phase 20 SROA differential harness helpers.
// Run with: node --test tools/phase20_sroa/harness.test.mjs
import test from 'node:test'
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import {
  generateBatch,
  generateCase,
  generateInputs,
  makeRng,
  mixSeed,
  renderCaseModule,
  renderModule,
  GLOBAL_COUNT,
  HOST_WRITE_MASK,
} from './generator.mjs'
import {
  classifyTrap,
  classifyTrapMessage,
  diffObservations,
  fnv1a32,
  hashMemory,
  makeHostImport,
  runOracle,
  summarizeObservation,
} from './observe.mjs'
import { oneStepReductions } from './shrink.mjs'
import { renderRunnerMbt, renderRunnerPkg, runnerExportNames } from './runner.mjs'

test('generator: same seed and case id reproduce the same AST and WAT', () => {
  const a = generateCase(12345, 77)
  const b = generateCase(12345, 77)
  assert.deepEqual(a, b)
  const c = generateCase(12345, 78)
  assert.notDeepEqual(a, c)
  assert.equal(a.seed, mixSeed(12345, 77))
  assert.equal(a.inputs.length >= 3, true)
})

test('generator: different master seeds diverge', () => {
  assert.notDeepEqual(generateCase(1, 5), generateCase(2, 5))
})

test('generator: batches share layout and slice the case range', () => {
  const b = generateBatch(20261223, 1, 4, 10)
  assert.equal(b.cases.length, 4)
  assert.equal(b.cases[0].caseId, 4)
  assert.equal(b.cases[3].caseId, 7)
  assert.equal(b.globals.length, GLOBAL_COUNT)
  const last = generateBatch(20261223, 2, 4, 10)
  assert.equal(last.cases.length, 2)
  assert.deepEqual(b.globals, last.globals)
})

test('generator: inputs include deterministic boundary-biased vectors', () => {
  const rng = makeRng(99)
  const x = generateInputs(1, rng, 3)
  const rng2 = makeRng(99)
  const y = generateInputs(1, rng2, 3)
  assert.deepEqual(x, y)
  for (const [a, b] of x) {
    assert.equal(Number.isInteger(a) && Number.isInteger(b), true)
    assert.equal(a >= 0 && a <= 0xffffffff, true)
    assert.equal(b >= 0 && b <= 0xffffffff, true)
  }
})

test('generator: every generated module in a sample validates with wat2wasm', () => {
  const wat2wasm = process.env.WAT2WASM || '/opt/homebrew/bin/wat2wasm'
  const dir = mkdtempSync(join(tmpdir(), 'p20sroa-'))
  try {
    for (let batch = 0; batch < 3; batch++) {
      const b = generateBatch(20261223, batch, 16, 48)
      const wat = renderModule(b)
      const watPath = join(dir, `b${batch}.wat`)
      const wasmPath = join(dir, `b${batch}.wasm`)
      writeFileSync(watPath, wat)
      execFileSync(wat2wasm, [watPath, '-o', wasmPath], { stdio: 'pipe' })
      const mod = new WebAssembly.Module(readFileSync(wasmPath))
      assert.equal(WebAssembly.Module.exports(mod).filter((e) => e.kind === 'function').length, 16 + 0)
    }
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('observe: FNV-1a 32-bit reference vectors', () => {
  assert.equal(fnv1a32(new Uint8Array([])), 0x811c9dc5)
  assert.equal(fnv1a32(new TextEncoder().encode('a')), 0xe40c292c)
  assert.equal(fnv1a32(new TextEncoder().encode('foobar')), 0xbf9cf968)
  assert.equal(hashMemory(new Uint8Array([1, 2, 3])), fnv1a32(new Uint8Array([1, 2, 3])))
})

test('observe: trap vocabulary of V8 and generated MoonBit normalizes consistently', () => {
  assert.equal(classifyTrapMessage('wasm trap: out of bounds memory access'), 'out_of_bounds')
  assert.equal(classifyTrapMessage('RuntimeError: out of bounds memory access'), 'out_of_bounds')
  assert.equal(classifyTrapMessage('wasm trap: i32.div_s'), 'arithmetic')
  assert.equal(classifyTrapMessage('divide by zero'), 'arithmetic')
  assert.equal(classifyTrapMessage('integer overflow'), 'arithmetic')
  assert.equal(classifyTrapMessage('remainder by zero'), 'arithmetic')
  assert.equal(classifyTrapMessage('wasm trap: unreachable'), 'unreachable')
  assert.equal(classifyTrapMessage('unreachable'), 'unreachable')
  assert.equal(classifyTrapMessage('wasm trap: something else'), 'other:wasm trap: something else')
  assert.equal(classifyTrap(new Error('plain js error')), 'host_error:plain js error')
})

test('observe: host import writes memory and returns deterministic value', () => {
  const mem = new Uint8Array(0x10000)
  const { host, state } = makeHostImport(() => mem)
  const r1 = host(0x1234)
  const r2 = host(-1)
  assert.equal(state.calls, 2)
  assert.equal(state.argSum, (0x1234 + -1) | 0)
  const dv = new DataView(mem.buffer)
  assert.equal(dv.getInt32(0x1234 & HOST_WRITE_MASK, true), (Math.imul(0x1234, 3) + 1) | 0)
  assert.equal(r1, ((0x1234 ^ 0x5a5a5a5a) + 1) | 0)
  assert.equal(r2, ((-1 ^ 0x5a5a5a5a) + 2) | 0)
})

function obs(over = {}) {
  return {
    trap: null,
    ret: 7,
    memLen: 65536,
    memHash: 0x1234,
    globals: [1, 2],
    hostCalls: 0,
    hostArgSum: 0,
    ...over,
  }
}

test('observe: diffObservations reports every observable channel', () => {
  assert.deepEqual(diffObservations(obs(), obs()), [])
  assert.deepEqual(diffObservations(obs(), obs({ trap: 'out_of_bounds' })), ['trap'])
  assert.deepEqual(diffObservations(obs(), obs({ ret: 8 })), ['return'])
  assert.deepEqual(diffObservations(obs(), obs({ memLen: 131072 })), ['memLen'])
  assert.deepEqual(diffObservations(obs(), obs({ memHash: 0x9999 })), ['memory'])
  assert.deepEqual(diffObservations(obs(), obs({ globals: [1, 3] })), ['global1'])
  assert.deepEqual(diffObservations(obs(), obs({ hostCalls: 1 })), ['hostCalls'])
  assert.deepEqual(diffObservations(obs(), obs({ hostArgSum: 5 })), ['hostArgSum'])
  assert.deepEqual(diffObservations({ error: 'x' }, obs()), ['harness_error'])
  // A trapped call has no return value to compare; memory/global/host are still compared.
  assert.deepEqual(diffObservations(obs({ trap: 'out_of_bounds', ret: null }), obs({ trap: 'out_of_bounds', ret: null, memHash: 1 })), ['memory'])
})

test('observe: summarizeObservation formats bits deterministically', () => {
  const s = summarizeObservation(obs({ ret: 0xffffffff, memHash: 0xab, globals: [-1, 2], hostArgSum: 0x10 }))
  assert.deepEqual(s, {
    trap: null,
    ret: '0xffffffff',
    memLen: 65536,
    memHash: '0x000000ab',
    globals: ['0xffffffff', '0x00000002'],
    hostCalls: 0,
    hostArgSum: '0x00000010',
  })
})

test('observe: runOracle traps and preserves post-trap memory (out-of-bounds store)', () => {
  const wat2wasm = process.env.WAT2WASM || '/opt/homebrew/bin/wat2wasm'
  const dir = mkdtempSync(join(tmpdir(), 'p20sroa-'))
  try {
    const wat = [
      '(module',
      '  (memory 1 4)',
      '  (export "memory" (memory 0))',
      '  (global $g0 (mut i32) (i32.const 11))',
      '  (export "g0" (global $g0))',
      '  (global $g1 (mut i32) (i32.const 22))',
      '  (export "g1" (global $g1))',
      '  (func (export "f0") (param $p i32) (param $q i32) (result i32)',
      '    (i32.store offset=0 (i32.const 8) (i32.const 111))',
      '    (i32.store offset=0 (i32.const 70000) (i32.const 222))',
      '    (global.set $g0 (i32.const 99))',
      '    (local.get $p))',
      ')',
    ].join('\n')
    const watPath = join(dir, 't.wat')
    const wasmPath = join(dir, 't.wasm')
    writeFileSync(watPath, wat)
    execFileSync(wat2wasm, [watPath, '-o', wasmPath], { stdio: 'pipe' })
    const bytes = readFileSync(wasmPath)
    const mod = new WebAssembly.Module(bytes)
    const o = runOracle(mod, 'f0', [1, 2])
    assert.equal(o.trap, 'out_of_bounds')
    assert.equal(o.ret, null)
    assert.equal(o.globals[0], 11, 'global.set after the trapping store must not run')
    assert.equal(o.globals[1], 22)
    // The first store is visible in post-trap memory.
    const inst = new WebAssembly.Instance(mod, { env: { host: () => 0 } })
    // runOracle already returns the hash; recompute expected bytes hash manually.
    const mem = new Uint8Array(65536)
    new DataView(mem.buffer).setInt32(8, 111, true)
    assert.equal(o.memHash, hashMemory(mem))
    assert.equal(typeof inst, 'object')
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('runner: exports cover every call_N plus observation accessors', () => {
  const names = runnerExportNames(3)
  assert.deepEqual(names, ['reset', 'mem_data', 'mem_len', 'global_get', 'host_calls', 'host_arg_sum', 'call_0', 'call_1', 'call_2'])
  const pkg = renderRunnerPkg('modx', 2)
  assert.match(pkg, /"call_0:call_0"/)
  assert.match(pkg, /"modx\/boot" @boot, "modx\/rt" @rt/)
  const mbt = renderRunnerMbt(2)
  assert.match(mbt, /pub fn call_1\(a : Int, b : Int\) -> Int \{ m\.val\.f1\(a, b\) \}/)
  assert.match(mbt, /pub fn global_get\(i : Int\) -> Int \{/)
  assert.equal((mbt.match(/if i == /g) || []).length, GLOBAL_COUNT)
})

test('shrink: oneStepReductions only removes or unwraps statements', () => {
  const c = generateCase(20261223, 3)
  const before = JSON.stringify(c)
  const reductions = [...oneStepReductions(c)]
  assert.equal(reductions.length > 0, true)
  // The source AST is never mutated.
  assert.equal(JSON.stringify(c), before)
  for (const r of reductions.slice(0, 50)) {
    const countBefore = countStmts(c.stmts)
    const countAfter = countStmts(r.ast.stmts)
    assert.equal(countAfter <= countBefore + 1, true, `unexpected growth for ${r.desc}`)
  }
})

function countStmts(list) {
  let n = list.length
  for (const s of list) {
    if (s.kind === 'if') n += countStmts(s.then) + countStmts(s.else)
    else if (s.kind === 'block') n += countStmts(s.before) + countStmts(s.after)
    else if (s.kind === 'loop') n += countStmts(s.body)
  }
  return n
}

