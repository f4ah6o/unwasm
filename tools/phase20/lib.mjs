// Pure helpers shared by the Phase 20 real-world benchmark runners and by
// node:test. Nothing here spawns processes or touches the network.
import { createHash } from 'node:crypto'
import { closeSync, openSync, readSync } from 'node:fs'

const HASH_CHUNK_BYTES = 64 * 1024

export function sha256File(path) {
  const hash = createHash('sha256')
  const fd = openSync(path, 'r')
  const buf = Buffer.allocUnsafe(HASH_CHUNK_BYTES)
  try {
    for (;;) {
      const n = readSync(fd, buf, 0, buf.length, null)
      if (n <= 0) break
      hash.update(n === buf.length ? buf : buf.subarray(0, n))
    }
  } finally {
    closeSync(fd)
  }
  return hash.digest('hex')
}

export function sha256Hex(data) {
  return createHash('sha256').update(data).digest('hex')
}

// Linear-interpolated quantile over an ascending array (same convention as
// tools/perf_compare/run.mjs so numbers are comparable with Phase 16/19).
export function quantile(sorted, p) {
  if (!Array.isArray(sorted) || sorted.length === 0) return null
  const n = sorted.length
  const idx = (n - 1) * p
  const lo = Math.floor(idx)
  const hi = Math.ceil(idx)
  return lo === hi ? sorted[lo] : sorted[lo] + (sorted[hi] - sorted[lo]) * (idx - lo)
}

export function summarize(samples) {
  const a = [...samples].filter((v) => typeof v === 'number' && Number.isFinite(v)).sort((x, y) => x - y)
  if (a.length === 0) {
    return {
      n: 0,
      min: null,
      p25: null,
      median: null,
      p75: null,
      p95: null,
      max: null,
      mean: null,
      variance: null,
      stddev: null,
    }
  }
  const mean = a.reduce((s, v) => s + v, 0) / a.length
  const variance = a.length >= 2 ? a.reduce((s, v) => s + (v - mean) ** 2, 0) / (a.length - 1) : 0
  return {
    n: a.length,
    min: a[0],
    p25: quantile(a, 0.25),
    median: quantile(a, 0.5),
    p75: quantile(a, 0.75),
    p95: quantile(a, 0.95),
    max: a[a.length - 1],
    mean,
    variance,
    stddev: Math.sqrt(variance),
  }
}

export function ratio(candidate, base) {
  return typeof candidate === 'number' && typeof base === 'number' && base > 0 ? candidate / base : null
}

// Parse the stderr of `/usr/bin/time -l` (macOS/BSD) or `/usr/bin/time -v`
// (GNU). Returns wall/user/sys in ms and peak RSS in bytes. Missing fields are
// null instead of guessed; callers record the raw text alongside.
export function parseTimeOutput(text) {
  const s = String(text ?? '')
  const out = { wall_ms: null, user_ms: null, sys_ms: null, max_rss_bytes: null }
  // BSD: "        0.18 real         0.15 user         0.02 sys"
  const bsd = s.match(/^\s*([\d.]+)\s+real\s+([\d.]+)\s+user\s+([\d.]+)\s+sys/m)
  if (bsd) {
    out.wall_ms = Number(bsd[1]) * 1000
    out.user_ms = Number(bsd[2]) * 1000
    out.sys_ms = Number(bsd[3]) * 1000
  }
  // BSD: "          12345678  maximum resident set size" (bytes)
  const bsdRss = s.match(/^\s*(\d+)\s+maximum resident set size/m)
  if (bsdRss) out.max_rss_bytes = Number(bsdRss[1])
  // GNU: "Elapsed (wall clock) time (h:mm:ss or m:ss): 0:00.12"
  const gnuWall = s.match(/Elapsed \(wall clock\) time.*?\):\s*([0-9:.]+)\s*$/m)
  if (gnuWall) {
    const parts = gnuWall[1].split(':').map(Number)
    let sec = 0
    for (const p of parts) sec = sec * 60 + p
    out.wall_ms = sec * 1000
  }
  const gnuUser = s.match(/User time \(seconds\):\s*([\d.]+)/)
  if (gnuUser) out.user_ms = Number(gnuUser[1]) * 1000
  const gnuSys = s.match(/System time \(seconds\):\s*([\d.]+)/)
  if (gnuSys) out.sys_ms = Number(gnuSys[1]) * 1000
  // GNU: "Maximum resident set size (kbytes): 1234"
  const gnuRss = s.match(/Maximum resident set size \(kbytes\):\s*(\d+)/)
  if (gnuRss) out.max_rss_bytes = Number(gnuRss[1]) * 1024
  return out
}

// Heuristic classification of a V8 CPU-profile call frame into the buckets
// requested by Phase 20. A name is never proof of a mechanism: the report
// keeps the raw top functions next to the bucket totals.
const HOTSPOT_RULES = [
  ['idle', (fn) => fn === '(idle)' || fn === '(program)'],
  ['gc', (fn, url) => /garbage collector|scavenge|mark.?compact|minor.?gc|major.?gc/i.test(fn) || /heap.*collect/i.test(url)],
  ['deopt', (fn) => /deopt|deoptimiz|bailout/i.test(fn)],
  [
    'dataview',
    (fn) => /DataView|get(Big)?(Int|Uint)(8|16|32|64)|set(Big)?(Int|Uint)(8|16|32|64)|getFloat(32|64)|setFloat(32|64)/.test(fn),
  ],
  ['bigint', (fn) => /bigint|asIntN|asUintN|BigInt64|BigUint64/i.test(fn)],
  ['bounds_check', (fn) => /check_v128|check_bytes|mem_addr|bounds|out.?of.?bounds|memory\.grow|grow_memory/i.test(fn)],
  [
    'simd_helper',
    (fn) => /(^|[^a-z])(simd|v128|i8x16|i16x8|i32x4|i64x2|f32x4|f64x2)([^a-z]|$)|extract_lane|replace_lane|swizzle|shuffle|bitselect|splat/i.test(fn),
  ],
  ['indirect_call', (fn) => /call_indirect|call_ref|fn_sig|dispatch_table|table\.get/i.test(fn)],
  ['allocation', (fn) => /alloc|malloc|realloc|\bfree\b|new Array|Array\.|\.push\b|\.slice\b|concat|subarray|ArrayBuffer|new Uint8Array|resize/i.test(fn)],
  ['state_machine', (fn) => /state|step|tick|exec|dispatch|run_loop|switch/i.test(fn)],
  ['call', (fn) => /^call|direct_call|invoke|\.apply\b|Reflect\./i.test(fn)],
  ['generated_body', (fn) => /^f_\d+$/.test(fn) || /^wasm_function/.test(fn) || /chunk_+\d+|chunk__/.test(fn)],
  ['runtime', (fn, url) => /\/rt\/|runtime/i.test(url) || /^rt\.|runtime/i.test(fn)],
]

export function classifyHotspot({ functionName = '', url = '' } = {}) {
  const fn = String(functionName ?? '')
  const u = String(url ?? '')
  for (const [category, test] of HOTSPOT_RULES) {
    if (test(fn, u)) return category
  }
  return 'other'
}

// Aggregate a V8 .cpuprofile (as written by `node --cpu-prof`) by self time.
// `samples[i]` is a node id and `timeDeltas[i]` is the microseconds since the
// previous sample. Returns raw function rows and category totals.
export function aggregateProfile(profile, { limit = 40, resolveWasmFunc = null } = {}) {
  const nodes = new Map()
  for (const n of profile?.nodes ?? []) nodes.set(n.id, n)
  const samples = profile?.samples ?? []
  const deltas = profile?.timeDeltas ?? []
  const byFn = new Map()
  let totalUs = 0
  for (let i = 0; i < samples.length; i++) {
    const dt = Math.max(0, Number(deltas[i] ?? 0))
    const node = nodes.get(samples[i])
    if (!node) continue
    const cf = node.callFrame ?? {}
    const functionName = cf.functionName || '(anonymous)'
    const url = cf.url || ''
    const key = `${functionName}\u0000${url}`
    const category = classifyHotspot({ functionName, url })
    const cur = byFn.get(key) ?? { function: functionName, url, category, self_us: 0, hits: 0 }
    cur.self_us += dt
    cur.hits += 1
    byFn.set(key, cur)
    totalUs += dt
  }
  const functions = [...byFn.values()].sort((a, b) => b.self_us - a.self_us)
  const categories = {}
  for (const f of functions) categories[f.category] = (categories[f.category] ?? 0) + f.self_us
  const pct = (us) => (totalUs > 0 ? (us / totalUs) * 100 : 0)
  return {
    total_us: totalUs,
    sample_count: samples.length,
    categories: Object.fromEntries(
      Object.entries(categories)
        .sort((a, b) => b[1] - a[1])
        .map(([k, v]) => [k, { self_us: v, percent: pct(v) }]),
    ),
    functions: functions.slice(0, limit).map((f) => {
      const mapped = typeof resolveWasmFunc === 'function' ? resolveWasmFunc({ functionName: f.function, url: f.url }) : null
      return mapped
        ? { ...f, percent: pct(f.self_us), wasm_func_index: mapped.wasm_func_index, wasm_name: mapped.wasm_name, chunk: mapped.chunk }
        : { ...f, percent: pct(f.self_us) }
    }),
  }
}

export function formatBytes(n) {
  if (typeof n !== 'number' || !Number.isFinite(n)) return '-'
  if (n < 1024) return `${n} B`
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KiB`
  if (n < 1024 * 1024 * 1024) return `${(n / (1024 * 1024)).toFixed(1)} MiB`
  return `${(n / (1024 * 1024 * 1024)).toFixed(2)} GiB`
}

// Parse `key=value` tokens from the CLI's ssa_simplify=[...] summary line.
export function parseCliApplied(stdout) {
  const text = String(stdout ?? '')
  const m = text.match(/ssa_simplify=\[([^\]]*)\]/)
  if (!m) return null
  const out = {}
  for (const part of m[1].split(',')) {
    const [k, v] = part.split('=')
    if (k && /^\d+$/.test(v ?? '')) out[k.trim()] = Number(v)
  }
  return out
}

// A benchmark record is only usable as an improvement when the output
// checksum matches the oracle; keep this rule in one tested place.
export function judgeResult({ checksum, expected, candidate }) {
  return checksumMatches(checksum, expected) && checksumMatches(checksum, candidate)
}

function checksumMatches(a, b) {
  return a !== null && a !== undefined && b !== null && b !== undefined && String(a) === String(b)
}
