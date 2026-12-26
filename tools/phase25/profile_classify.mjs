#!/usr/bin/env node
/**
 * Phase 25 V8 CPU profile classifier for unwasm-generated DuckDB JS.
 *
 * Classifies top N functions into Phase 25 buckets:
 *   generated_wasm_func, bigint, dataview, bounds_check, dispatch,
 *   indirect_call, snapshot_restore, closure_alloc, eh, memcpy, gc,
 *   runtime_host, idle, other
 *
 * Maps hot generated functions back to original Wasm function indices using
 * the generated directory's func reverse map (tools/phase20/manifest.mjs)
 * and naming conventions.
 */
import { readFileSync, writeFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { buildFuncReverseMap, lookupGeneratedFunc } from '../phase20/manifest.mjs'

const PHASE25_RULES = [
  ['idle', (fn) => fn === '(idle)' || fn === '(program)' || fn === '(root)'],
  ['gc', (fn, url) => fn === '(garbage collector)' || /garbage collector|scavenge|mark.?compact|minor.?gc|major.?gc/i.test(fn) || /heap.*collect/i.test(url)],
  ['eh', (fn) => /legacy_eh|catch|throw|exception|unwind|__cxa_|invoke_[a-z]+|setThrew|eh_tag|try_table/i.test(fn)],
  ['snapshot_restore', (fn) => /snapshot|restore|save_state|load_state|spill|reload/i.test(fn)],
  ['memcpy', (fn) => /memory_copy|memory_fill|memcpy|memset|memmove|copyWithin|\.set\b.*Uint8/i.test(fn)],
  ['dataview', (fn) => /DataView|get(Big)?(Int|Uint)(8|16|32|64)|set(Big)?(Int|Uint)(8|16|32|64)|getFloat(32|64)|setFloat(32|64)|load_(i|u|f)(8|16|32|64)|store_(i|f)(8|16|32|64)/i.test(fn)],
  ['bigint', (fn) => /bigint|asIntN|asUintN|BigInt64|BigUint64|i64_|u64_|int64|uint64/i.test(fn)],
  ['bounds_check', (fn) => /check_v128|check_bytes|mem_addr|bounds|out.?of.?bounds|memory_grow|grow_memory|ensure_view/i.test(fn)],
  ['indirect_call', (fn) => /call_indirect|call_ref|fn_sig|dispatch_table|table_get|table\.get|elem_drop/i.test(fn)],
  ['closure_alloc', (fn) => /closure|make_closure|alloc|malloc|realloc|\bfree\b|new Array|Array\.|\.push\b|\.slice\b|concat|subarray|ArrayBuffer|Uint8Array|Int32Array|resize/i.test(fn)],
  ['dispatch', (fn) => /dispatch|trampoline|state_machine|run_loop|step|tick|switch/i.test(fn)],
  ['generated_wasm_func', (fn, url) => /(?:^|\$)(?:f|func)_\d+(?:$|\$)/.test(fn) || /^wasm_function/.test(fn) || /chunk_+\d+|chunk__/.test(fn) || /\/split\/|chunk_\d+\.m?js/.test(url)],
  ['runtime_host', (fn, url) => /emscripten|duckdb-node|\/rt\/|runtime/i.test(url) || /^rt\.|runtime/i.test(fn)],
]

export function classifyPhase25Hotspot({ functionName = '', url = '' } = {}) {
  const fn = String(functionName ?? '')
  const u = String(url ?? '')
  for (const [category, test] of PHASE25_RULES) {
    if (test(fn, u)) return category
  }
  return 'other'
}

export function extractWasmFuncHint(functionName) {
  const fn = String(functionName ?? '')
  const m = fn.match(/(?:^|\$)(?:f|func)_(\d+)(?:$|\$)/)
  if (m) return Number(m[1])
  return null
}

export function analyzeCpuProfile(profile, { limit = 30, generatedDir = null } = {}) {
  const reverseMap = generatedDir ? buildFuncReverseMap(generatedDir) : null
  const nodes = new Map()
  for (const n of profile?.nodes ?? []) nodes.set(n.id, n)

  const samples = profile?.samples ?? []
  const deltas = profile?.timeDeltas ?? []
  const byFn = new Map()
  let totalUs = 0
  let activeUs = 0

  for (let i = 0; i < samples.length; i++) {
    const dt = Math.max(0, Number(deltas[i] ?? 0))
    const node = nodes.get(samples[i])
    if (!node) continue
    const cf = node.callFrame ?? {}
    const functionName = cf.functionName || '(anonymous)'
    const url = cf.url || ''
    const lineNumber = cf.lineNumber ?? null
    const key = `${functionName}\u0000${url}`
    const category = classifyPhase25Hotspot({ functionName, url })
    const cur = byFn.get(key) ?? {
      function: functionName,
      url,
      line: lineNumber,
      category,
      self_us: 0,
      hits: 0,
    }
    cur.self_us += dt
    cur.hits += 1
    byFn.set(key, cur)
    totalUs += dt
    if (category !== 'idle') activeUs += dt
  }

  const allFunctions = [...byFn.values()].sort((a, b) => b.self_us - a.self_us)
  const categories = {}
  for (const f of allFunctions) {
    categories[f.category] = (categories[f.category] ?? 0) + f.self_us
  }

  const pctTotal = (us) => (totalUs > 0 ? (us / totalUs) * 100 : 0)
  const pctActive = (us) => (activeUs > 0 ? (us / activeUs) * 100 : 0)

  const topFunctions = allFunctions.slice(0, limit).map((f, idx) => {
    const mapped = reverseMap ? lookupGeneratedFunc(reverseMap, { functionName: f.function, url: f.url }) : null
    const hintIdx = mapped?.wasm_func_index ?? extractWasmFuncHint(f.function)
    return {
      rank: idx + 1,
      function: f.function,
      category: f.category,
      self_ms: f.self_us / 1000,
      pct_total: pctTotal(f.self_us),
      pct_active: f.category === 'idle' ? 0 : pctActive(f.self_us),
      hits: f.hits,
      wasm_func_index: hintIdx,
      wasm_name: mapped?.wasm_name ?? null,
      chunk: mapped?.chunk ?? null,
      url: f.url,
      line: f.line,
    }
  })

  return {
    schema: 'unwasm-phase25-cpu-profile-v1',
    sample_count: samples.length,
    total_ms: totalUs / 1000,
    active_ms: activeUs / 1000,
    categories: Object.fromEntries(
      Object.entries(categories)
        .sort((a, b) => b[1] - a[1])
        .map(([k, v]) => [k, { self_ms: v / 1000, pct_total: pctTotal(v), pct_active: k === 'idle' ? 0 : pctActive(v) }]),
    ),
    top_functions: topFunctions,
  }
}

function main() {
  const argv = process.argv.slice(2)
  let profilePath = null
  let generatedDir = null
  let limit = 30
  let outPath = null
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--profile') profilePath = argv[++i]
    else if (a === '--generated') generatedDir = argv[++i]
    else if (a === '--limit') limit = Number(argv[++i])
    else if (a === '--out') outPath = argv[++i]
    else throw new Error(`unknown option: ${a}`)
  }
  if (!profilePath) throw new Error('--profile <file.cpuprofile> is required')
  const raw = JSON.parse(readFileSync(resolve(profilePath), 'utf8'))
  const summary = analyzeCpuProfile(raw, { limit, generatedDir: generatedDir ? resolve(generatedDir) : null })
  if (outPath) writeFileSync(resolve(outPath), JSON.stringify(summary, null, 2))
  else console.log(JSON.stringify(summary, null, 2))
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  main()
}
