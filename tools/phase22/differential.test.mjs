// Phase 22 (R22-07 / P2-03 / P2-04): Complete seeded differential test comparing
// --ssa-simplify=none, default, --ssa-simplify=all, and --ssa-simplify=all,demand-i64
// across ALL THREE engines:
//   1. Node.js native WebAssembly.Instance (oracle)
//   2. MoonBit JS (--target js --release)
//   3. MoonBit Native (--target native --release)
//
// Covers:
//   - sibling loops, nested loops + if/else, memory loads/stores, i64 narrowing
//   - loop zero-trip avoiding trap (div_s inside loop MUST NOT be hoisted)
//   - strict trap occurrence vs trap kind classification (P2-04):
//       * separates startup_failure / normal_exit / non_trap_exception / abnormal_exit / wasm_trap
//       * normalizes JS ($PanicError: wasm trap: ...) and Native (wasm trap: ... + SIGABRT)
//       * strictly distinguishes memory_oob vs i32_div_s (no loose OR matching)
//       * explicitly documents runtime diagnostic granularity limitation:
//         emitter_rt.mbt:1079-1080 emits `wasm trap: i32.div_s` for BOTH division by zero
//         and signed division overflow (INT32_MIN / -1), so generated runtime diagnostics
//         cannot distinguish div_by_zero from div_overflow (Wasm oracle distinguishes both).
//   - pre-trap memory effect verification:
//       * Wasm oracle: runtime verification (mem[16] === 0x24681357 after trap)
//       * MoonBit JS: runtime verification (catches $PanicError and reads mem[16] === 0x24681357)
//         + static instruction-order verification (store_i32 precedes i32_div_s)
//       * MoonBit Native: static instruction-order verification + isolated trap verification
//         (Native abort() terminates the process via SIGABRT without in-process recovery)
//   - reproducible PRNG seed (UNWASM_DIFF_SEED) + fixture saving on failure
import test from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const ROOT = resolve(process.cwd())
const CLI = join(ROOT, '_build/native/release/build/cmd/main/main.exe')
const SEED = Number(process.env.UNWASM_DIFF_SEED || 20261224) >>> 0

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
  // 0: (i32, i32) -> i32  sibling_loops_mem(x, n)
  // 1: (i32, i32) -> i32  nested_loop_if(x, n)
  // 2: (i32, i32) -> i32  trap_div_loop(a, b)      -- zero-trip if a==0; traps on b==0 or INT_MIN/-1 when a!=0
  // 3: (i64, i32) -> i32  demand_i64_mix(x, shift)
  // 4: (i32, i32) -> i32  trap_div_direct(a, b)    -- direct i32.div_s(a, b)
  // 5: (i32, i32) -> i32  trap_oob_store(addr, v)  -- stores v at addr and reads it back
  // 6: (i32, i32) -> i32  pre_trap_mem_div(marker, b) -- writes marker to mem[16], then i32.div_s(10, b)
  const typeSec = sec(1, [
    ...uleb(7),
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I64, I32, 1, I32,
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I32, I32, 1, I32,
    0x60, 2, I32, I32, 1, I32,
  ])
  const funcSec = sec(3, [...uleb(7), 0, 1, 2, 3, 4, 5, 6])
  // Fixed 2-page memory (min=2, max=2 -> 131072 bytes)
  const memSec = sec(5, [...uleb(1), 0x01, ...uleb(2), ...uleb(2)])
  const exportSec = sec(7, [
    ...uleb(8),
    ...str('memory'), 0x02, 0,
    ...str('sibling_loops_mem'), 0x00, 0,
    ...str('nested_loop_if'), 0x00, 1,
    ...str('trap_div_loop'), 0x00, 2,
    ...str('demand_i64_mix'), 0x00, 3,
    ...str('trap_div_direct'), 0x00, 4,
    ...str('trap_oob_store'), 0x00, 5,
    ...str('pre_trap_mem_div'), 0x00, 6,
  ])

  // f0: sibling_loops_mem(x, n) -> i32
  const f0 = funcBody([[2, I32]], [
    0x20, 1, 0x21, 3,
    0x03, 0x40,
      0x20, 0, 0x20, 0, 0x6c,
      0x20, 2, 0x6a, 0x21, 2,
      0x41, ...sleb(0), 0x20, 2, 0x36, 0x02, ...uleb(0),
      0x20, 3, 0x41, ...sleb(1), 0x6b, 0x22, 3, 0x0d, 0x00,
    0x0b,
    0x20, 1, 0x21, 3,
    0x03, 0x40,
      0x20, 0, 0x41, ...sleb(3), 0x6a,
      0x41, ...sleb(0), 0x28, 0x02, ...uleb(0),
      0x73,
      0x20, 2, 0x6a, 0x21, 2,
      0x20, 3, 0x41, ...sleb(1), 0x6b, 0x22, 3, 0x0d, 0x00,
    0x0b,
    0x20, 2,
  ])

  // f1: nested_loop_if(x, n) -> i32
  const f1 = funcBody([[3, I32]], [
    0x20, 1, 0x21, 3,
    0x03, 0x40,
      0x41, ...sleb(3), 0x21, 4,
      0x03, 0x40,
        0x20, 3, 0x41, ...sleb(1), 0x71,
        0x04, 0x40,
          0x20, 2, 0x20, 0, 0x20, 0, 0x6c, 0x6a, 0x21, 2,
        0x05,
          0x20, 2, 0x20, 0, 0x20, 4, 0x6a, 0x6b, 0x21, 2,
        0x0b,
        0x20, 4, 0x41, ...sleb(1), 0x6b, 0x22, 4, 0x0d, 0x00,
      0x0b,
      0x20, 3, 0x41, ...sleb(1), 0x6b, 0x22, 3, 0x0d, 0x00,
    0x0b,
    0x20, 2,
  ])

  // f2: trap_div_loop(a, b) -> i32
  const f2 = funcBody([[1, I32]], [
    0x02, 0x40,
      0x20, 0, 0x45, 0x0d, 0x00, // zero-trip guard: if a == 0, skip loop (no trap even if b == 0)
      0x03, 0x40,
        0x20, 0, 0x20, 1, 0x6d, // i32.div_s(a, b)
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
    0x7c,
    0x20, 1, 0xad,
    0x86,
    0x42, ...sleb(0x55),
    0x85,
    0xa7,
  ])

  // f4: trap_div_direct(a, b) -> i32
  const f4 = funcBody([], [
    0x20, 0, 0x20, 1, 0x6d, // i32.div_s(a, b)
  ])

  // f5: trap_oob_store(addr, v) -> i32
  const f5 = funcBody([], [
    0x20, 0, 0x20, 1, 0x36, 0x02, ...uleb(0), // i32.store(addr, v)
    0x20, 0, 0x28, 0x02, ...uleb(0),          // i32.load(addr)
  ])

  // f6: pre_trap_mem_div(marker, b) -> i32
  // Writes marker to mem[16] BEFORE executing i32.div_s(10, b).
  const f6 = funcBody([], [
    0x41, ...sleb(16), 0x20, 0, 0x36, 0x02, ...uleb(0), // mem[16] = marker
    0x41, ...sleb(10), 0x20, 1, 0x6d,                   // i32.div_s(10, b)
  ])

  const codeSec = sec(10, [...uleb(7), ...f0, ...f1, ...f2, ...f3, ...f4, ...f5, ...f6])
  return Uint8Array.from([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00, ...typeSec, ...funcSec, ...memSec, ...exportSec, ...codeSec])
}

function collectGeneratedMbt(dir) {
  let text = ''
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name)
    if (entry.isDirectory()) {
      if (entry.name === 'runner' || entry.name === 'runner_js_probe' || entry.name === '_build') continue
      text += collectGeneratedMbt(full)
    } else if (entry.name.endsWith('.mbt')) {
      text += '\n' + readFileSync(full, 'utf8')
    }
  }
  return text
}

/**
 * Normalize a raw Wasm trap reason string into a canonical trap kind.
 *
 * Runtime diagnostic granularity note:
 *   `emitter_rt.mbt` (`i32_div_s`) emits `"wasm trap: i32.div_s"` for BOTH
 *   division by zero (`b == 0`) AND signed division overflow (`INT32_MIN / -1`).
 *   Therefore, `'i32_div_s'` is intentionally distinct from `'div_by_zero'` and
 *   `'div_overflow'`; we never claim the generated runtime distinguishes those
 *   two sub-cases when its diagnostic message does not.
 */
function normalizeTrapReason(reason) {
  const r = reason.trim()
  if (/^out of bounds memory access$/i.test(r) || /^memory access out of bounds$/i.test(r)) {
    return 'memory_oob'
  }
  if (/^(integer )?divide by zero$/i.test(r)) {
    return 'div_by_zero'
  }
  if (/^(integer overflow|divide result unrepresentable)$/i.test(r)) {
    return 'div_overflow'
  }
  if (/^i32\.div_s$/i.test(r)) {
    return 'i32_div_s'
  }
  if (/^out of bounds table access$/i.test(r)) {
    return 'table_oob'
  }
  if (/^unreachable$/i.test(r)) {
    return 'unreachable'
  }
  if (/^unaligned atomic$/i.test(r)) {
    return 'unaligned_atomic'
  }
  return 'unknown_wasm_trap'
}

/**
 * Classify a child process execution into one of:
 *   - 'startup_failure'    (spawn error, ENOENT/EACCES, status 126/127, JS module/syntax load error)
 *   - 'normal_exit'        (status === 0 && signal == null)
 *   - 'wasm_trap'          (abnormal termination + explicit target-normalized `wasm trap: <reason>`)
 *   - 'non_trap_exception' (uncaught JS/runtime exception without `wasm trap:`)
 *   - 'abnormal_exit'      (other non-zero exit code or signal without `wasm trap:`)
 */
function classifyProcessOutcome(result, target) {
  const stdout = result.stdout || ''
  const stderr = result.stderr || ''

  if (result.error != null || result.status === 126 || result.status === 127) {
    return {
      category: 'startup_failure',
      trapKind: null,
      rawReason: null,
      status: result.status,
      signal: result.signal,
      detail: result.error ? String(result.error.message || result.error) : stderr.trim(),
    }
  }

  if (
    target === 'js' &&
    /\b(SyntaxError|ERR_MODULE_NOT_FOUND|MODULE_NOT_FOUND|Cannot find module)\b/.test(stderr)
  ) {
    return {
      category: 'startup_failure',
      trapKind: null,
      rawReason: null,
      status: result.status,
      signal: result.signal,
      detail: stderr.trim(),
    }
  }

  if (result.status === 0 && result.signal == null) {
    return {
      category: 'normal_exit',
      trapKind: null,
      rawReason: null,
      status: 0,
      signal: null,
      detail: stdout.trim(),
    }
  }

  // Target-normalized trap line extraction (from stderr only; never loose OR).
  // - JS target:     `$PanicError: wasm trap: <reason>`
  // - Native target: `wasm trap: <reason>` (with SIGABRT on Unix or non-zero exit on Windows)
  const trapMatch =
    target === 'js'
      ? stderr.match(/^\$PanicError:\s*wasm trap:\s*(.+)$/m)
      : stderr.match(/^wasm trap:\s*(.+)$/m)

  if (trapMatch) {
    const rawReason = trapMatch[1].trim()
    return {
      category: 'wasm_trap',
      trapKind: normalizeTrapReason(rawReason),
      rawReason,
      status: result.status,
      signal: result.signal,
      detail: stderr.trim(),
    }
  }

  if (/\b(Error|TypeError|ReferenceError|RangeError|URIError|EvalError|AssertionError|\$PanicError):/.test(stderr)) {
    return {
      category: 'non_trap_exception',
      trapKind: null,
      rawReason: null,
      status: result.status,
      signal: result.signal,
      detail: stderr.trim(),
    }
  }

  return {
    category: 'abnormal_exit',
    trapKind: null,
    rawReason: null,
    status: result.status,
    signal: result.signal,
    detail: stderr.trim(),
  }
}

/** Step 1: Verify that a genuine Wasm trap occurred (distinct from normal exit, startup failure, exception, or crash). */
function assertTrapOccurred(outcome, label) {
  assert.equal(
    outcome.category,
    'wasm_trap',
    `${label}: expected category='wasm_trap', got '${outcome.category}' (status=${outcome.status}, signal=${outcome.signal})\n${outcome.detail}`,
  )
}

/** Step 2: Verify the exact canonical trap kind (never accepts a different trap kind). */
function assertTrapKind(outcome, expectedKind, label) {
  assertTrapOccurred(outcome, label)
  assert.equal(
    outcome.trapKind,
    expectedKind,
    `${label}: expected trapKind='${expectedKind}', got '${outcome.trapKind}' (rawReason=${JSON.stringify(outcome.rawReason)})`,
  )
}

function assertTraps(cmd, args, cwd, target, expectedKind, label) {
  const r = spawnSync(cmd, args, { cwd, encoding: 'utf8' })
  const outcome = classifyProcessOutcome(r, target)
  assertTrapKind(outcome, expectedKind, label)
  return outcome
}

function assertOracleTraps(fn, expectedKind, label) {
  let caught = null
  try {
    fn()
  } catch (err) {
    caught = err
  }
  assert.ok(caught instanceof WebAssembly.RuntimeError, `${label}: expected WebAssembly.RuntimeError, got ${caught}`)
  const actualKind = normalizeTrapReason(String(caught.message || ''))
  assert.equal(
    actualKind,
    expectedKind,
    `${label}: oracle expected trapKind='${expectedKind}', got '${actualKind}' (message=${JSON.stringify(caught.message)})`,
  )
}

test('P2-04 trap classification negative tests: rejects mismatched trap kinds, normal exit, startup failure, exceptions, and crashes', () => {
  // 1. Cross-target diagnostic normalization: JS & Native produce identical classified outcomes
  const jsOob = classifyProcessOutcome(
    { status: 1, signal: null, stdout: '', stderr: '$PanicError: wasm trap: out of bounds memory access\n    at $panic' },
    'js',
  )
  const natOob = classifyProcessOutcome(
    { status: null, signal: 'SIGABRT', stdout: '', stderr: 'wasm trap: out of bounds memory access\n' },
    'native',
  )
  assert.equal(jsOob.category, 'wasm_trap')
  assert.equal(jsOob.trapKind, 'memory_oob')
  assert.equal(natOob.category, 'wasm_trap')
  assert.equal(natOob.trapKind, 'memory_oob')

  const jsDiv = classifyProcessOutcome(
    { status: 1, signal: null, stdout: '', stderr: '$PanicError: wasm trap: i32.div_s\n    at $panic' },
    'js',
  )
  const natDiv = classifyProcessOutcome(
    { status: null, signal: 'SIGABRT', stdout: '', stderr: 'wasm trap: i32.div_s\n' },
    'native',
  )
  assert.equal(jsDiv.trapKind, 'i32_div_s')
  assert.equal(natDiv.trapKind, 'i32_div_s')

  // 2. Negative test: div-by-zero / i32_div_s expected, memory OOB occurred -> MUST FAIL
  assert.throws(() => assertTrapKind(jsOob, 'div_by_zero', 'neg-js-div0-got-oob'), /expected trapKind='div_by_zero', got 'memory_oob'/)
  assert.throws(() => assertTrapKind(jsOob, 'i32_div_s', 'neg-js-div-got-oob'), /expected trapKind='i32_div_s', got 'memory_oob'/)
  assert.throws(() => assertTrapKind(natOob, 'i32_div_s', 'neg-nat-div-got-oob'), /expected trapKind='i32_div_s', got 'memory_oob'/)

  // 3. Negative test: memory OOB expected, div-by-zero / i32_div_s occurred -> MUST FAIL
  assert.throws(() => assertTrapKind(jsDiv, 'memory_oob', 'neg-js-oob-got-div'), /expected trapKind='memory_oob', got 'i32_div_s'/)
  assert.throws(() => assertTrapKind(natDiv, 'memory_oob', 'neg-nat-oob-got-div'), /expected trapKind='memory_oob', got 'i32_div_s'/)

  // 4. Negative test: do NOT falsely accept coarse 'i32_div_s' when fine-grained 'div_by_zero' or 'div_overflow' is expected
  assert.throws(() => assertTrapKind(jsDiv, 'div_by_zero', 'neg-coarse-vs-div0'), /expected trapKind='div_by_zero', got 'i32_div_s'/)
  assert.throws(() => assertTrapKind(jsDiv, 'div_overflow', 'neg-coarse-vs-ovf'), /expected trapKind='div_overflow', got 'i32_div_s'/)

  // 5. Negative test: trap expected, normal exit (status=0) -> MUST FAIL
  assert.throws(
    () => assertTraps('node', ['-e', 'process.exit(0)'], ROOT, 'js', 'i32_div_s', 'neg-normal-exit'),
    /expected category='wasm_trap', got 'normal_exit'/,
  )

  // 6. Negative test: trap expected, unrelated abnormal process exit (status=1 without trap) -> MUST FAIL
  assert.throws(
    () => assertTraps('node', ['-e', 'process.exit(1)'], ROOT, 'js', 'i32_div_s', 'neg-abnormal-exit'),
    /expected category='wasm_trap', got 'abnormal_exit'/,
  )

  // 7. Negative test: trap expected, unrelated JS exception (not a wasm trap) -> MUST FAIL
  assert.throws(
    () => assertTraps('node', ['-e', 'throw new TypeError("unrelated exception")'], ROOT, 'js', 'i32_div_s', 'neg-non-trap-exc'),
    /expected category='wasm_trap', got 'non_trap_exception'/,
  )

  // 8. Negative test: trap expected, startup failure (missing binary & JS SyntaxError) -> MUST FAIL
  assert.throws(
    () => assertTraps('/nonexistent/unwasm_missing_binary', [], ROOT, 'native', 'memory_oob', 'neg-startup-enoent'),
    /expected category='wasm_trap', got 'startup_failure'/,
  )
  assert.throws(
    () => assertTraps('node', ['-e', 'function('], ROOT, 'js', 'memory_oob', 'neg-startup-syntax'),
    /expected category='wasm_trap', got 'startup_failure'/,
  )
})

test('P2-03/P2-04 differential: JS & Native match Wasm oracle across all 4 profiles with strict trap classification and pre-trap memory verification', () => {
  assert.ok(existsSync(CLI), `CLI binary not found at ${CLI}`)
  const work = mkdtempSync(join(tmpdir(), 'unwasm-p22-diff-'))
  let failed = false
  try {
    const wasmBytes = buildDifferentialWasm()
    const wasmPath = join(work, 'diff.wasm')
    writeFileSync(wasmPath, wasmBytes)

    // Deterministic seeded test vectors
    const rng = mulberry32(SEED)
    const cases = []
    for (let i = 0; i < 16; i++) {
      const x = (rng() % 200) - 100
      const n = (rng() % 8) + 1
      const b = (rng() % 7) + 1
      const x64 = BigInt(rng()) | (BigInt(rng()) << 32n)
      const sh = rng() % 16
      cases.push({ x, n, b, x64: BigInt.asIntN(64, x64), sh })
    }
    // Zero-trip loop edge case: trap_div_loop(0, 0) MUST NOT trap!
    cases.push({ x: 0, n: 1, b: 0, x64: -1n, sh: 0 })

    // Save fixture metadata if requested
    if (process.env.UNWASM_SAVE_FIXTURE_DIR) {
      mkdirSync(process.env.UNWASM_SAVE_FIXTURE_DIR, { recursive: true })
      writeFileSync(join(process.env.UNWASM_SAVE_FIXTURE_DIR, 'diff.wasm'), wasmBytes)
      writeFileSync(
        join(process.env.UNWASM_SAVE_FIXTURE_DIR, 'seed_cases.json'),
        JSON.stringify({ seed: SEED, cases: cases.map((c) => ({ ...c, x64: c.x64.toString() })) }, null, 2),
      )
    }

    // 1. Oracle: Node.js native WebAssembly.Instance (normal cases)
    const mod = new WebAssembly.Module(wasmBytes)
    const inst = new WebAssembly.Instance(mod)
    const memView = new DataView(inst.exports.memory.buffer)
    const expected = cases.map((c, idx) => {
      const r0 = inst.exports.sibling_loops_mem(c.x, c.n) | 0
      const m0 = memView.getInt32(0, true) | 0
      const r1 = inst.exports.nested_loop_if(c.x, c.n) | 0
      const r2 = inst.exports.trap_div_loop(c.x === 0 && c.b === 0 ? 0 : c.n, c.b) | 0
      const r3 = inst.exports.demand_i64_mix(c.x64, c.sh) | 0
      const r4 = inst.exports.pre_trap_mem_div(0x13572468 + idx, 2) | 0
      const m16 = memView.getInt32(16, true) | 0
      return `C${idx}|${r0}|${m0}|${r1}|${r2}|${r3}|${r4}|${m16}`
    })

    // 2. Oracle: Verify all 4 trap cases with exact Wasm oracle trap kinds,
    //    AND verify pre-trap memory effect persists in Wasm memory after trap!
    const trapInst = new WebAssembly.Instance(mod)
    const trapMem = new DataView(trapInst.exports.memory.buffer)
    assertOracleTraps(() => trapInst.exports.trap_div_loop(3, 0), 'div_by_zero', 'oracle div-by-zero')
    assertOracleTraps(() => trapInst.exports.trap_div_direct(-2147483648, -1), 'div_overflow', 'oracle signed div overflow')
    assertOracleTraps(() => trapInst.exports.trap_oob_store(131072, 42), 'memory_oob', 'oracle memory OOB')
    assertOracleTraps(() => trapInst.exports.pre_trap_mem_div(0x24681357, 0), 'div_by_zero', 'oracle pre-trap div-by-zero')
    assert.equal(trapMem.getInt32(16, true), 0x24681357, 'oracle pre-trap memory write to mem[16] MUST persist on trap')

    // 3. Test all 4 simplification profiles on BOTH MoonBit JS and MoonBit Native
    for (const [mode, flag] of [
      ['none', '--ssa-simplify=none'],
      ['default', null],
      ['all', '--ssa-simplify=all'],
      ['all_demand_i64', '--ssa-simplify=all,demand-i64'],
    ]) {
      const outDir = join(work, `gen_${mode}`)
      const cliArgs = flag ? [flag, wasmPath, outDir, `p22/diff_${mode}`] : [wasmPath, outDir, `p22/diff_${mode}`]
      const tr = spawnSync(CLI, cliArgs, { encoding: 'utf8' })
      assert.equal(tr.status, 0, `transpile (${mode}) failed:\n${tr.stdout}\n${tr.stderr}`)

      // Static instruction-order check (applies to both JS and Native):
      // store_i32 MUST precede i32_div_s in generated f_6 (pre_trap_mem_div)
      const genSrc = collectGeneratedMbt(outDir)
      const fnIdx = genSrc.indexOf('pub fn f_6(')
      assert.ok(fnIdx >= 0, `generated code (${mode}) must define f_6 (pre_trap_mem_div)`)
      const fnSlice = genSrc.slice(fnIdx, fnIdx + 600)
      const storePos = fnSlice.indexOf('store_i32')
      const divPos = fnSlice.indexOf('i32_div_s')
      assert.ok(storePos >= 0 && divPos > storePos, `generated f_6 (${mode}) must emit store_i32 BEFORE i32_div_s`)

      const runnerDir = join(outDir, 'runner')
      mkdirSync(runnerDir, { recursive: true })
      writeFileSync(
        join(runnerDir, 'moon.pkg'),
        `import {\n  "p22/diff_${mode}/boot",\n  "moonbitlang/core/env",\n}\n\npkgtype(kind: "executable")\n`,
      )

      const caseLines = cases
        .map((c, idx) => {
          const divA = c.x === 0 && c.b === 0 ? 0 : c.n
          return `  {\n    let r0 = m.sibling_loops_mem(${c.x}, ${c.n})\n    let m0 = mem.load_i32(0)\n    let r1 = m.nested_loop_if(${c.x}, ${c.n})\n    let r2 = m.trap_div_loop(${divA}, ${c.b})\n    let r3 = m.demand_i64_mix(${c.x64}L, ${c.sh})\n    let r4 = m.pre_trap_mem_div(${0x13572468 + idx}, 2)\n    let m16 = mem.load_i32(16)\n    println("C${idx}|\\{r0}|\\{m0}|\\{r1}|\\{r2}|\\{r3}|\\{r4}|\\{m16}")\n  }`
        })
        .join('\n')

      writeFileSync(
        join(runnerDir, 'main.mbt'),
        `///|
fn main {
  let args = @env.args()
  let cmd = if args.length() > 1 { args[args.length() - 1] } else { "normal" }
  let m = @boot.Module::new()
  let mem = m.memory()
  match cmd {
    "trap_div0" => {
      let _ = m.trap_div_loop(3, 0)
    }
    "trap_div_ovf" => {
      let _ = m.trap_div_direct(-2147483648, -1)
    }
    "trap_oob" => {
      let _ = m.trap_oob_store(131072, 42)
    }
    "trap_pre_mem" => {
      let _ = m.pre_trap_mem_div(0x24681357, 0)
    }
    _ => {
${caseLines}
    }
  }
}
`,
      )

      // JS runtime probe package to catch $PanicError in-process and read mem[16] AFTER trap
      const jsProbeDir = join(outDir, 'runner_js_probe')
      mkdirSync(jsProbeDir, { recursive: true })
      writeFileSync(
        join(jsProbeDir, 'moon.pkg'),
        `import {\n  "p22/diff_${mode}/boot",\n}\n\nsupported_targets = "js"\n\npkgtype(kind: "executable")\n`,
      )
      writeFileSync(
        join(jsProbeDir, 'main.mbt'),
        `///|
extern "js" fn js_try_catch(f : () -> Unit) -> String =
  #| (f) => { try { f(); return ""; } catch (e) { return String(e && e.message ? e.message : e); } }

///|
fn main {
  let m = @boot.Module::new()
  let mem = m.memory()
  mem.store_i32(16, 0)
  let err = js_try_catch(fn() { let _ = m.pre_trap_mem_div(0x24681357, 0) })
  let mem16 = mem.load_i32(16)
  println("PRE_TRAP_JS|\\{err}|\\{mem16}")
}
`,
      )

      // Build BOTH JS and Native runners once per profile
      const jsBuild = spawnSync('moon', ['build', '--target', 'js', '--release', 'runner'], { cwd: outDir, encoding: 'utf8' })
      assert.equal(jsBuild.status, 0, `JS build (${mode}) failed:\n${jsBuild.stdout}\n${jsBuild.stderr}`)

      const jsProbeBuild = spawnSync('moon', ['build', '--target', 'js', '--release', 'runner_js_probe'], { cwd: outDir, encoding: 'utf8' })
      assert.equal(jsProbeBuild.status, 0, `JS probe build (${mode}) failed:\n${jsProbeBuild.stdout}\n${jsProbeBuild.stderr}`)

      const natBuild = spawnSync('moon', ['build', '--target', 'native', '--release', 'runner'], { cwd: outDir, encoding: 'utf8' })
      assert.equal(natBuild.status, 0, `Native build (${mode}) failed:\n${natBuild.stdout}\n${natBuild.stderr}`)

      const jsBin = join(outDir, '_build/js/release/build/runner/runner.js')
      const jsProbeBin = join(outDir, '_build/js/release/build/runner_js_probe/runner_js_probe.js')
      const natBin = join(outDir, '_build/native/release/build/runner/runner.exe')
      assert.ok(existsSync(jsBin), `JS runner artifact missing at ${jsBin}`)
      assert.ok(existsSync(jsProbeBin), `JS probe artifact missing at ${jsProbeBin}`)
      assert.ok(existsSync(natBin), `Native runner artifact missing at ${natBin}`)

      // Normal execution comparison: JS vs Native vs WebAssembly oracle
      const jsRun = spawnSync('node', [jsBin, 'normal'], { cwd: outDir, encoding: 'utf8' })
      assert.equal(jsRun.status, 0, `JS run (${mode}) failed:\n${jsRun.stdout}\n${jsRun.stderr}`)
      const jsOut = jsRun.stdout.trim().split('\n').filter((l) => l.startsWith('C'))
      assert.deepEqual(jsOut, expected, `JS output mismatch for profile=${mode} (seed=${SEED})`)

      const natRun = spawnSync(natBin, ['normal'], { cwd: outDir, encoding: 'utf8' })
      assert.equal(natRun.status, 0, `Native run (${mode}) failed:\n${natRun.stdout}\n${natRun.stderr}`)
      const natOut = natRun.stdout.trim().split('\n').filter((l) => l.startsWith('C'))
      assert.deepEqual(natOut, expected, `Native output mismatch for profile=${mode} (seed=${SEED})`)

      // Runtime verification of pre-trap memory effect on generated MoonBit JS
      const jsProbeRun = spawnSync('node', [jsProbeBin], { cwd: outDir, encoding: 'utf8' })
      assert.equal(jsProbeRun.status, 0, `JS pre-trap probe (${mode}) failed:\n${jsProbeRun.stdout}\n${jsProbeRun.stderr}`)
      const probeLine = jsProbeRun.stdout.trim().split('\n').find((l) => l.startsWith('PRE_TRAP_JS|'))
      assert.ok(probeLine, `JS pre-trap probe (${mode}) missing PRE_TRAP_JS output:\n${jsProbeRun.stdout}`)
      const [, errMsg, mem16Str] = probeLine.split('|')
      assert.equal(errMsg, 'wasm trap: i32.div_s', `JS pre-trap probe (${mode}) expected exact trap 'wasm trap: i32.div_s', got ${JSON.stringify(errMsg)}`)
      assert.equal(Number(mem16Str), 0x24681357, `JS pre-trap probe (${mode}) mem[16] MUST persist 0x24681357 after trap`)

      // Isolated trap verification on BOTH JS and Native with strict kind classification.
      // Note: emitter_rt.mbt maps both div-by-zero and signed div overflow to `wasm trap: i32.div_s`,
      // so both `trap_div0` and `trap_div_ovf` classify as `'i32_div_s'` (distinct from `'memory_oob'`).
      for (const [trapCase, expectedKind] of [
        ['trap_div0', 'i32_div_s'],
        ['trap_div_ovf', 'i32_div_s'],
        ['trap_oob', 'memory_oob'],
        ['trap_pre_mem', 'i32_div_s'],
      ]) {
        assertTraps('node', [jsBin, trapCase], outDir, 'js', expectedKind, `JS ${mode} ${trapCase}`)
        assertTraps(natBin, [trapCase], outDir, 'native', expectedKind, `Native ${mode} ${trapCase}`)
      }

      // Live negative cross-checks on compiled JS & Native binaries (once, on default profile)
      if (mode === 'default') {
        assert.throws(
          () => assertTraps('node', [jsBin, 'trap_oob'], outDir, 'js', 'i32_div_s', 'live-neg-js-oob-as-div'),
          /expected trapKind='i32_div_s', got 'memory_oob'/,
        )
        assert.throws(
          () => assertTraps('node', [jsBin, 'trap_div0'], outDir, 'js', 'memory_oob', 'live-neg-js-div-as-oob'),
          /expected trapKind='memory_oob', got 'i32_div_s'/,
        )
        assert.throws(
          () => assertTraps(natBin, ['trap_oob'], outDir, 'native', 'i32_div_s', 'live-neg-nat-oob-as-div'),
          /expected trapKind='i32_div_s', got 'memory_oob'/,
        )
        assert.throws(
          () => assertTraps(natBin, ['trap_div0'], outDir, 'native', 'memory_oob', 'live-neg-nat-div-as-oob'),
          /expected trapKind='memory_oob', got 'i32_div_s'/,
        )
      }
    }
  } catch (err) {
    failed = true
    throw err
  } finally {
    if (!failed) {
      rmSync(work, { recursive: true, force: true })
    } else {
      console.error(`[P2-03/P2-04] Preserved failing fixture directory for seed=${SEED}: ${work}`)
    }
  }
})
