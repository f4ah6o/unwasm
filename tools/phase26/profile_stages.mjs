#!/usr/bin/env node
/**
 * Phase 26 stage-separated V8 profiler & hotspot analyzer for unwasm.
 *
 * Features:
 *   - Dynamically probes available Node.js / V8 diagnostic flags (Node 18/22/24)
 *   - Computes BOTH self time AND inclusive time by walking the V8 CPU profile
 *     call tree (`nodes` + `children`), with recursion-safe per-sample dedup
 *   - Tracks call/hit counts and generated JS function byte/line sizes
 *   - Stage-separated profiling markers: init_esm_compile, runtime_init,
 *     ddl_load, sql_exec, result_fetch
 *   - Parses V8 `--trace-opt`, `--trace-deopt`, and `--trace-gc` logs
 *   - Annotates top-N (default 30) hotspots with reverse-mapped symbols,
 *     opt/deopt status, deopt reasons, and structural pattern tags
 */
import { spawnSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { dirname, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { classifyPhase25Hotspot, extractWasmFuncHint } from '../phase25/profile_classify.mjs'
import { buildSymbolMap, resolveSymbol } from './symbol_map.mjs'

const __dirname = dirname(fileURLToPath(import.meta.url))

export const PROFILE_REPORT_SCHEMA = 'unwasm-phase26-stage-profile-v1'
export const STAGE_NAMES = Object.freeze([
  'init_esm_compile',
  'runtime_init',
  'ddl_load',
  'sql_exec',
  'result_fetch',
])

const CANDIDATE_V8_FLAGS = [
  '--trace-opt',
  '--trace-opt-verbose',
  '--trace-opt-stats',
  '--trace-deopt',
  '--trace-deopt-verbose',
  '--trace-gc',
  '--trace-gc-nvp',
  '--trace-turbo-inlining',
  '--log-function-events',
  '--prof',
]

const CANDIDATE_NODE_FLAGS = [
  '--cpu-prof',
  '--cpu-prof-dir',
  '--cpu-prof-name',
]

/**
 * Dynamically probe Node.js / V8 diagnostic flags supported by the current binary.
 */
export function probeV8Flags({ nodeBin = process.execPath } = {}) {
  const v8Res = spawnSync(nodeBin, ['--v8-options'], { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 })
  const helpRes = spawnSync(nodeBin, ['--help'], { encoding: 'utf8', maxBuffer: 4 * 1024 * 1024 })
  const v8Text = `${v8Res.stdout ?? ''}\n${v8Res.stderr ?? ''}`
  const helpText = `${helpRes.stdout ?? ''}\n${helpRes.stderr ?? ''}`
  const supported = {}

  for (const flag of CANDIDATE_NODE_FLAGS) {
    const escaped = flag.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
    supported[flag] = new RegExp(`(?:^|\\s)${escaped}(?:=|\\s|$)`).test(helpText)
  }
  for (const flag of CANDIDATE_V8_FLAGS) {
    const escaped = flag.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
    supported[flag] = new RegExp(`(?:^|\\s)${escaped}(?:\\s|$)`).test(v8Text)
  }

  const recommendedFlags = []
  for (const f of ['--cpu-prof', '--trace-opt', '--trace-deopt', '--trace-gc']) {
    if (supported[f]) recommendedFlags.push(f)
  }
  return {
    node_version: process.version,
    supported,
    recommended_flags: recommendedFlags,
  }
}

/**
 * Lightweight stage marker helper for benchmark harnesses.
 * Uses `process.hrtime.bigint()` to produce microsecond intervals aligned to
 * a CPU profile's `startTime` (or relative offsets from tracker creation).
 */

export const TIME_ORIGIN_MONOTONIC = 'hrtime_monotonic'
export const TIME_ORIGIN_V8_PROFILE = 'v8_profile_start'
export const STAGE_BOUNDARY_RULE = 'proportional'

export function monotonicNowUs() {
  return Number(process.hrtime.bigint() / 1000n)
}

export function validateTimestampUnit(unit = 'us') {
  if (unit !== 'us' && unit !== 'ms') {
    throw new Error(`Invalid timestamp unit: ${unit} (expected 'us' or 'ms')`)
  }
  return unit
}

export function toMicroseconds(value, unit = 'us') {
  validateTimestampUnit(unit)
  if (typeof value !== 'number' || !Number.isFinite(value)) {
    throw new Error(`Non-finite timestamp value: ${value}`)
  }
  return unit === 'ms' ? value * 1000 : value
}

export function validateCpuProfile(profile) {
  if (!profile || typeof profile !== 'object') {
    throw new Error('Incomplete CPU profile: profile object is missing')
  }
  if (!Array.isArray(profile.nodes) || profile.nodes.length === 0) {
    throw new Error('Incomplete CPU profile: nodes array is missing or empty')
  }
  if (!Array.isArray(profile.samples) || !Array.isArray(profile.timeDeltas)) {
    throw new Error('Incomplete CPU profile: samples or timeDeltas missing')
  }
  if (profile.samples.length !== profile.timeDeltas.length) {
    throw new Error(
      `Incomplete CPU profile: samples.length (${profile.samples.length}) !== timeDeltas.length (${profile.timeDeltas.length})`,
    )
  }
  const startTime = profile.startTime
  const endTime = profile.endTime
  if (typeof startTime !== 'number' || !Number.isFinite(startTime)) {
    throw new Error(`Incomplete CPU profile: invalid startTime (${startTime})`)
  }
  if (typeof endTime !== 'number' || !Number.isFinite(endTime) || endTime < startTime) {
    throw new Error(`Incomplete CPU profile: invalid endTime (${endTime} < ${startTime})`)
  }
  return {
    start_time_us: startTime,
    end_time_us: endTime,
    duration_us: endTime - startTime,
    sample_count: profile.samples.length,
    time_origin: TIME_ORIGIN_V8_PROFILE,
    timestamp_unit: 'us',
  }
}

export function validateAndNormalizeStageRanges(stageInput, profileMeta, { allowOverlap = false, expectedWorkerId = null } = {}) {
  const isPayload = stageInput && !Array.isArray(stageInput) && Array.isArray(stageInput.ranges)
  const rawRanges = isPayload ? stageInput.ranges : stageInput
  if (!Array.isArray(rawRanges) || rawRanges.length === 0) {
    throw new Error('Stage ranges are missing or empty')
  }
  const payloadMode = isPayload ? stageInput.timestamp_mode ?? null : null
  const payloadUnit = isPayload ? stageInput.timestamp_unit ?? 'us' : 'us'
  const payloadCal = isPayload ? stageInput.calibration ?? null : null
  const payloadWorker = isPayload ? stageInput.worker_id ?? null : null
  const payloadCalibrated = isPayload ? stageInput.calibrated : undefined

  if (expectedWorkerId !== null && payloadWorker !== null && String(payloadWorker) !== String(expectedWorkerId)) {
    throw new Error(`Worker identity mismatch: expected ${expectedWorkerId}, got ${payloadWorker}`)
  }

  const firstMode = rawRanges[0]?.timestamp_mode ?? payloadMode ?? 'relative'
  if (firstMode !== 'relative' && firstMode !== 'absolute') {
    throw new Error(`Invalid timestamp_mode: ${firstMode}`)
  }
  if (firstMode === 'relative' && payloadCalibrated === false) {
    throw new Error('Missing clock alignment: stage payload explicitly marked uncalibrated')
  }

  let offsetToRelativeUs = 0
  let calibrated = firstMode === 'relative'
  if (firstMode === 'absolute') {
    if (!payloadCal || typeof payloadCal.profile_start_us !== 'number' || typeof payloadCal.monotonic_at_start_us !== 'number') {
      throw new Error('Missing clock alignment: absolute stage markers require explicit calibration against profile.startTime')
    }
    if (payloadCal.profile_start_us !== profileMeta.start_time_us) {
      throw new Error(
        `Clock calibration mismatch: calibration.profile_start_us (${payloadCal.profile_start_us}) !== profile.startTime (${profileMeta.start_time_us})`,
      )
    }
    offsetToRelativeUs = -payloadCal.monotonic_at_start_us
    calibrated = true
  }

  const normalized = []
  for (let i = 0; i < rawRanges.length; i++) {
    const r = rawRanges[i]
    const mode = r.timestamp_mode ?? payloadMode ?? firstMode
    if (mode !== firstMode) {
      throw new Error(`Mixed timestamp_mode in stage ranges at index ${i}: ${mode} !== ${firstMode}`)
    }
    const unit = validateTimestampUnit(r.timestamp_unit ?? payloadUnit ?? 'us')
    const rawStart = toMicroseconds(r.start_us ?? r.start, unit)
    const rawEnd = toMicroseconds(r.end_us ?? r.end, unit)
    if (rawEnd < rawStart) {
      throw new Error(`Invalid stage range '${r.name}': end (${rawEnd}) < start (${rawStart})`)
    }
    const startUs = rawStart + offsetToRelativeUs
    const endUs = rawEnd + offsetToRelativeUs
    if (startUs < -1) {
      throw new Error(`Stage range '${r.name}' starts before profile origin (${startUs}us)`)
    }
    normalized.push({
      name: String(r.name),
      start_us: Math.max(0, startUs),
      end_us: Math.max(0, endUs),
      timestamp_mode: 'relative',
      timestamp_unit: 'us',
      calibrated,
      worker_id: r.worker_id ?? payloadWorker ?? null,
    })
  }

  normalized.sort((a, b) => a.start_us - b.start_us || a.end_us - b.end_us)
  if (!allowOverlap) {
    for (let i = 1; i < normalized.length; i++) {
      if (normalized[i].start_us < normalized[i - 1].end_us) {
        throw new Error(
          `Overlapping stage ranges: '${normalized[i - 1].name}' [${normalized[i - 1].start_us}, ${normalized[i - 1].end_us}) overlaps '${normalized[i].name}' [${normalized[i].start_us}, ${normalized[i].end_us})`,
        )
      }
    }
  }
  return { ranges: normalized, calibrated, boundary_rule: STAGE_BOUNDARY_RULE }
}

export class StageTracker {
  constructor(epochUsOrOpts = 0) {
    const opts = typeof epochUsOrOpts === 'object' && epochUsOrOpts !== null ? epochUsOrOpts : { epochUs: epochUsOrOpts }
    this.epochUs = opts.epochUs ?? 0
    this.timestampMode = opts.timestampMode ?? 'relative'
    this.timestampUnit = validateTimestampUnit(opts.timestampUnit ?? 'us')
    this.pid = opts.pid ?? process.pid
    this.workerId = opts.workerId ?? 'main'
    this.t0 = process.hrtime.bigint()
    this.createdMonotonicUs = Number(this.t0 / 1000n)
    this.calibration = null
    this.active = null
    this.ranges = []
  }

  calibrate({ profileStartTimeUs, monotonicAtStartUs = null } = {}) {
    if (typeof profileStartTimeUs !== 'number' || !Number.isFinite(profileStartTimeUs)) {
      throw new Error(`Invalid profileStartTimeUs for calibration: ${profileStartTimeUs}`)
    }
    const anchor = monotonicAtStartUs ?? this.createdMonotonicUs
    this.calibration = {
      profile_start_us: profileStartTimeUs,
      monotonic_at_start_us: anchor,
      time_origin: TIME_ORIGIN_MONOTONIC,
    }
    return this.calibration
  }

  nowUs() {
    if (this.timestampMode === 'absolute') {
      return Number(process.hrtime.bigint() / 1000n)
    }
    return this.epochUs + Number((process.hrtime.bigint() - this.t0) / 1000n)
  }

  start(name) {
    const now = this.nowUs()
    if (this.active) {
      this.ranges.push({
        name: this.active.name,
        start_us: this.active.start_us,
        end_us: now,
        timestamp_mode: this.timestampMode,
        timestamp_unit: 'us',
        worker_id: this.workerId,
      })
    }
    this.active = { name, start_us: now }
  }

  end(name = null) {
    if (!this.active) return
    if (name && this.active.name !== name) return
    const now = this.nowUs()
    this.ranges.push({
      name: this.active.name,
      start_us: this.active.start_us,
      end_us: now,
      timestamp_mode: this.timestampMode,
      timestamp_unit: 'us',
      worker_id: this.workerId,
    })
    this.active = null
  }

  mark(name) {
    this.start(name)
  }

  toRanges() {
    const out = this.ranges.slice()
    if (this.active) {
      out.push({
        name: this.active.name,
        start_us: this.active.start_us,
        end_us: this.nowUs(),
        timestamp_mode: this.timestampMode,
        timestamp_unit: 'us',
        worker_id: this.workerId,
      })
    }
    return out
  }

  toPayload() {
    return {
      time_origin: TIME_ORIGIN_MONOTONIC,
      timestamp_mode: this.timestampMode,
      timestamp_unit: 'us',
      pid: this.pid,
      worker_id: this.workerId,
      calibrated: this.timestampMode === 'relative' ? true : this.calibration !== null,
      calibration: this.calibration,
      ranges: this.toRanges(),
    }
  }
}

/**
 * Parse V8 `--trace-opt` / `--trace-opt-verbose` output.
 * Returns `{ by_function: { [name]: { tiers, events, status } }, total_events }`.
 */
export function parseV8OptTrace(text) {
  const byFunction = {}
  let totalEvents = 0
  if (!text) return { by_function: byFunction, total_events: 0 }

  const ensure = (name) => {
    if (!byFunction[name]) {
      byFunction[name] = { tiers: [], events: 0, completed: 0, aborted: 0, disabled: 0, status: 'unknown' }
    }
    return byFunction[name]
  }

  for (const rawLine of String(text).split('\n')) {
    const line = rawLine.trim()
    if (!line.startsWith('[')) continue

    // Completed optimizing: [completed optimizing 0x... <JSFunction foo ...> (target TURBOFAN) ...]
    let m = line.match(/\[completed optimizing\s+0x[0-9a-f]+\s+<JSFunction\s+([^\s>(]+)[^>]*>(?:\s*\(target\s+([A-Z0-9_]+)\))?/i)
    if (m) {
      const rec = ensure(m[1])
      rec.events++
      rec.completed++
      const tier = (m[2] || 'OPTIMIZED').toLowerCase()
      if (!rec.tiers.includes(tier)) rec.tiers.push(tier)
      rec.status = tier
      totalEvents++
      continue
    }

    // Marking for optimization: [marking 0x... <JSFunction foo ...> for optimization to TURBOFAN/MAGLEV ...]
    m = line.match(/\[marking\s+0x[0-9a-f]+\s+<JSFunction\s+([^\s>(]+)[^>]*>\s+for\s+(?:concurrent\s+)?optimization\s+to\s+([A-Z0-9_]+)/i)
    if (m) {
      const rec = ensure(m[1])
      rec.events++
      const tier = m[2].toLowerCase()
      if (!rec.tiers.includes(tier)) rec.tiers.push(tier)
      if (rec.status === 'unknown') rec.status = `queued_${tier}`
      totalEvents++
      continue
    }

    // Aborted / disabled optimization
    m = line.match(/\[(aborted|disabled)\s+optimiz(?:ing|ation)\s+(?:for\s+)?0x[0-9a-f]+\s+<JSFunction\s+([^\s>(]+)/i)
    if (m) {
      const rec = ensure(m[2])
      rec.events++
      if (m[1].toLowerCase() === 'aborted') {
        rec.aborted++
        if (rec.completed === 0) rec.status = 'aborted'
      } else {
        rec.disabled++
        if (rec.completed === 0) rec.status = 'disabled'
      }
      totalEvents++
    }
  }
  return { by_function: byFunction, total_events: totalEvents }
}

/**
 * Parse V8 `--trace-deopt` / `--trace-deopt-verbose` output.
 * Returns `{ by_function: { [name]: { count, kinds, reasons } }, total_deopts }`.
 */
export function parseV8DeoptTrace(text) {
  const byFunction = {}
  let totalDeopts = 0
  if (!text) return { by_function: byFunction, total_deopts: 0 }

  for (const rawLine of String(text).split('\n')) {
    const line = rawLine.trim()
    if (!line.startsWith('[bailout')) continue
    const m = line.match(/\[bailout\s+\(kind:\s*([^,)]+),\s*reason:\s*([^)]+)\):\s*begin\.\s*deoptimizing\s+0x[0-9a-f]+\s+<JSFunction\s+([^\s>(]+)/i)
    if (!m) continue
    const kind = m[1].trim()
    const reason = m[2].trim()
    const fnName = m[3].trim()
    if (!byFunction[fnName]) {
      byFunction[fnName] = { count: 0, kinds: [], reasons: [] }
    }
    const rec = byFunction[fnName]
    rec.count++
    if (!rec.kinds.includes(kind)) rec.kinds.push(kind)
    if (!rec.reasons.includes(reason)) rec.reasons.push(reason)
    totalDeopts++
  }
  return { by_function: byFunction, total_deopts: totalDeopts }
}

/**
 * Parse V8 `--trace-gc` output.
 */
export function parseV8GcTrace(text) {
  const events = []
  const byType = {}
  let totalPauseMs = 0
  if (!text) return { count: 0, total_pause_ms: 0, by_type: byType, events }

  for (const rawLine of String(text).split('\n')) {
    const m = rawLine.match(/\]\s+(\d+(?:\.\d+)?)\s+ms:\s+([A-Za-z-]+(?:\s+\([^)]+\))?)\s+([\d.]+)\s+\(([\d.]+)\)\s*->\s*([\d.]+)\s+\(([\d.]+)\)\s*MB,\s*([\d.]+)/)
    if (!m) continue
    const timestampMs = Number(m[1])
    const kind = m[2].trim()
    const beforeMb = Number(m[3])
    const afterMb = Number(m[5])
    const pauseMs = Number(m[7])
    totalPauseMs += pauseMs
    const baseType = kind.split(/\s+/)[0]
    if (!byType[baseType]) byType[baseType] = { count: 0, pause_ms: 0 }
    byType[baseType].count++
    byType[baseType].pause_ms += pauseMs
    events.push({ timestamp_ms: timestampMs, kind, before_mb: beforeMb, after_mb: afterMb, pause_ms: pauseMs })
  }
  return { count: events.length, total_pause_ms: totalPauseMs, by_type: byType, events }
}

/**
 * Annotate a hotspot with structural tags useful to Wave 2 Agents D, E, F.
 */
export function annotateHotspotPattern({ functionName = '', url = '', category = '', deoptInfo = null } = {}) {
  const fn = String(functionName ?? '')
  const u = String(url ?? '')
  const tags = []

  if (/\bget\s+(?:data|byte_len|pages|buffer)\b|w2m_(?:i|u|f)\d+|_w2m_dv|js_(?:load|store)_/.test(fn) || /emscripten-core\.mjs/.test(u)) {
    tags.push('memory_accessor')
  }
  if (/check_v128|check_bytes|bounds|out.?of.?bounds|memory_grow|ensure_view/i.test(fn)) {
    tags.push('bounds_check')
  }
  if (/br_table|dispatch|trampoline|state_machine|run_loop/i.test(fn)) {
    tags.push('branch_dispatcher')
  }
  if (/call_indirect|call_ref|fn_sig|table_get/i.test(fn)) {
    tags.push('indirect_call')
  }
  if (/DataView|get(Big)?(Int|Uint)(8|16|32|64)|set(Big)?(Int|Uint)(8|16|32|64)|getFloat|setFloat/i.test(fn)) {
    tags.push('dataview_fallback')
  }
  if (/bigint|asIntN|asUintN|BigInt64|BigUint64/i.test(fn)) {
    tags.push('bigint_box')
  }
  if (category === 'gc') tags.push('gc')
  if (category === 'eh') tags.push('eh')
  if (category === 'memcpy') tags.push('memcpy')
  if (category === 'closure_alloc') tags.push('closure_alloc')
  if (deoptInfo && deoptInfo.count > 0) {
    tags.push('deoptimized')
    if (deoptInfo.reasons.some((r) => /wrong map|polymorphic|megamorphic|insufficient type feedback/i.test(r))) {
      tags.push('polymorphic_site')
    }
  }
  return [...new Set(tags)]
}

/**
 * Analyze a V8 `.cpuprofile` object, computing BOTH self and inclusive times,
 * optional stage separation, symbol mapping, and V8 opt/deopt/GC annotations.
 */
export function analyzeCpuProfileTree(
  profile,
  {
    limit = 30,
    symbolMap = null,
    optTrace = null,
    deoptTrace = null,
    gcTrace = null,
    stageRanges = null,
  } = {},
) {
  const nodes = new Map()
  const parentOf = new Map()
  for (const n of profile?.nodes ?? []) {
    nodes.set(n.id, n)
  }
  for (const n of profile?.nodes ?? []) {
    for (const childId of n.children ?? []) {
      if (!parentOf.has(childId)) parentOf.set(childId, n.id)
    }
  }

  const samples = profile?.samples ?? []
  const deltas = profile?.timeDeltas ?? []
  const byFn = new Map()
  const stageBuckets = new Map()

  const ensureFn = (node) => {
    const cf = node.callFrame ?? {}
    const functionName = cf.functionName || '(anonymous)'
    const url = cf.url || ''
    const key = `${functionName}\u0000${url}`
    let cur = byFn.get(key)
    if (!cur) {
      cur = {
        function: functionName,
        url,
        line: cf.lineNumber ?? null,
        category: classifyPhase25Hotspot({ functionName, url }),
        self_us: 0,
        inclusive_us: 0,
        self_hits: 0,
        inclusive_hits: 0,
      }
      byFn.set(key, cur)
    }
    return { key, cur }
  }

  const findStage = (relUs) => {
    if (!Array.isArray(stageRanges) || stageRanges.length === 0) return null
    for (const r of stageRanges) {
      if (relUs >= r.start_us && relUs < r.end_us) return r.name
    }
    return null
  }

  let totalUs = 0
  let activeUs = 0
  let elapsedUs = 0

  for (let i = 0; i < samples.length; i++) {
    const dt = Math.max(0, Number(deltas[i] ?? 0))
    const sampleStartUs = elapsedUs
    elapsedUs += dt
    const leafNode = nodes.get(samples[i])
    if (!leafNode) continue

    const leaf = ensureFn(leafNode)
    leaf.cur.self_us += dt
    leaf.cur.self_hits += 1
    totalUs += dt
    if (leaf.cur.category !== 'idle') activeUs += dt

    // Walk up call tree for inclusive time; deduplicate recursive frames per sample.
    const seenKeys = new Set()
    const seenNodeIds = new Set()
    let curNode = leafNode
    while (curNode && !seenNodeIds.has(curNode.id)) {
      seenNodeIds.add(curNode.id)
      const entry = ensureFn(curNode)
      if (!seenKeys.has(entry.key)) {
        seenKeys.add(entry.key)
        entry.cur.inclusive_us += dt
        entry.cur.inclusive_hits += 1
      }
      const pId = parentOf.get(curNode.id)
      curNode = pId !== undefined ? nodes.get(pId) : null
    }

    const stageName = findStage(sampleStartUs)
    if (stageName) {
      let sb = stageBuckets.get(stageName)
      if (!sb) {
        sb = { name: stageName, total_us: 0, active_us: 0, sample_count: 0, by_fn: new Map() }
        stageBuckets.set(stageName, sb)
      }
      sb.total_us += dt
      if (leaf.cur.category !== 'idle') sb.active_us += dt
      sb.sample_count += 1
      const sfn = sb.by_fn.get(leaf.key) ?? {
        function: leaf.cur.function,
        url: leaf.cur.url,
        category: leaf.cur.category,
        self_us: 0,
        hits: 0,
      }
      sfn.self_us += dt
      sfn.hits += 1
      sb.by_fn.set(leaf.key, sfn)
    }
  }

  const allFns = [...byFn.values()].sort((a, b) => b.self_us - a.self_us || b.inclusive_us - a.inclusive_us)
  const categories = {}
  for (const f of allFns) {
    categories[f.category] = (categories[f.category] ?? 0) + f.self_us
  }

  const pctTotal = (us) => (totalUs > 0 ? (us / totalUs) * 100 : 0)
  const pctActive = (us) => (activeUs > 0 ? (us / activeUs) * 100 : 0)

  const topFunctions = allFns.slice(0, limit).map((f, idx) => {
    const mapped = symbolMap ? resolveSymbol(symbolMap, { functionName: f.function, url: f.url }) : null
    const hintIdx = mapped?.wasm_func_index ?? extractWasmFuncHint(f.function)
    const optInfo = optTrace?.by_function?.[f.function] ?? null
    const deoptInfo = deoptTrace?.by_function?.[f.function] ?? null
    const annotations = annotateHotspotPattern({
      functionName: f.function,
      url: f.url,
      category: f.category,
      deoptInfo,
    })
    return {
      rank: idx + 1,
      function: f.function,
      category: f.category,
      self_ms: f.self_us / 1000,
      inclusive_ms: f.inclusive_us / 1000,
      pct_self_total: pctTotal(f.self_us),
      pct_self_active: f.category === 'idle' ? 0 : pctActive(f.self_us),
      pct_inclusive_total: pctTotal(f.inclusive_us),
      self_hits: f.self_hits,
      inclusive_hits: f.inclusive_hits,
      wasm_func_index: hintIdx,
      wasm_name: mapped?.wasm_name ?? null,
      chunk: mapped?.chunk ?? null,
      fn_name: mapped?.fn_name ?? null,
      mbt_file: mapped?.mbt_file ?? null,
      mbt_line: mapped?.mbt_line ?? null,
      byte_size: mapped?.byte_size ?? null,
      line_count: mapped?.line_count ?? null,
      opt_status: optInfo?.status ?? (deoptInfo ? 'deoptimized' : 'unknown'),
      opt_tiers: optInfo?.tiers ?? [],
      deopt_count: deoptInfo?.count ?? 0,
      deopt_reasons: deoptInfo?.reasons ?? [],
      annotations,
      url: f.url,
      line: f.line,
    }
  })

  const stages = {}
  for (const [stageName, sb] of stageBuckets.entries()) {
    const topStage = [...sb.by_fn.values()]
      .sort((a, b) => b.self_us - a.self_us)
      .slice(0, 10)
      .map((s) => ({
        function: s.function,
        category: s.category,
        self_ms: s.self_us / 1000,
        pct_stage_total: sb.total_us > 0 ? (s.self_us / sb.total_us) * 100 : 0,
        hits: s.hits,
      }))
    stages[stageName] = {
      total_ms: sb.total_us / 1000,
      active_ms: sb.active_us / 1000,
      sample_count: sb.sample_count,
      top_functions: topStage,
    }
  }

  return {
    schema: PROFILE_REPORT_SCHEMA,
    sample_count: samples.length,
    total_ms: totalUs / 1000,
    active_ms: activeUs / 1000,
    categories: Object.fromEntries(
      Object.entries(categories)
        .sort((a, b) => b[1] - a[1])
        .map(([k, v]) => [k, { self_ms: v / 1000, pct_total: pctTotal(v), pct_active: k === 'idle' ? 0 : pctActive(v) }]),
    ),
    stages,
    gc: gcTrace
      ? { count: gcTrace.count, total_pause_ms: gcTrace.total_pause_ms, by_type: gcTrace.by_type }
      : null,
    top_functions: topFunctions,
  }
}

export function formatMarkdownReport(report) {
  const lines = []
  lines.push(`# Phase 26 V8 Profile Report`)
  lines.push(``)
  lines.push(`- Samples: ${report.sample_count} | Total: ${report.total_ms.toFixed(2)} ms | Active: ${report.active_ms.toFixed(2)} ms`)
  if (report.gc) {
    lines.push(`- GC: ${report.gc.count} events, ${report.gc.total_pause_ms.toFixed(2)} ms total pause`)
  }
  lines.push(``)
  if (report.stages && Object.keys(report.stages).length > 0) {
    lines.push(`## Stages`)
    lines.push(`| Stage | Total (ms) | Active (ms) | Samples |`)
    lines.push(`| --- | ---: | ---: | ---: |`)
    for (const [name, s] of Object.entries(report.stages)) {
      lines.push(`| ${name} | ${s.total_ms.toFixed(2)} | ${s.active_ms.toFixed(2)} | ${s.sample_count} |`)
    }
    lines.push(``)
  }
  lines.push(`## Top ${report.top_functions.length} Hotspots`)
  lines.push(`| # | Function | Category | Self (ms) | Incl (ms) | Self % | Hits | Wasm | Opt | Size (B) | Tags |`)
  lines.push(`| ---: | --- | --- | ---: | ---: | ---: | ---: | --- | --- | ---: | --- |`)
  for (const f of report.top_functions) {
    const wasm = f.wasm_func_index !== null ? `#${f.wasm_func_index}${f.wasm_name ? ` ${f.wasm_name}` : ''}` : '-'
    const opt = f.deopt_count > 0 ? `${f.opt_status} (${f.deopt_count} deopt)` : f.opt_status
    const size = f.byte_size !== null ? String(f.byte_size) : '-'
    const tags = f.annotations.length > 0 ? f.annotations.join(', ') : '-'
    lines.push(`| ${f.rank} | \`${f.function}\` | ${f.category} | ${f.self_ms.toFixed(2)} | ${f.inclusive_ms.toFixed(2)} | ${f.pct_self_total.toFixed(1)}% | ${f.self_hits} | ${wasm} | ${opt} | ${size} | ${tags} |`)
  }
  return lines.join('\n') + '\n'
}

function main() {
  const argv = process.argv.slice(2)
  let probe = false
  let profilePath = null
  let generatedDir = null
  let splitDir = null
  let wasmPath = null
  let optLog = null
  let deoptLog = null
  let gcLog = null
  let stagesPath = null
  let limit = 30
  let format = 'json'
  let outPath = null

  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--probe-flags') probe = true
    else if (a === '--profile') profilePath = resolve(argv[++i])
    else if (a === '--generated') generatedDir = resolve(argv[++i])
    else if (a === '--split') splitDir = resolve(argv[++i])
    else if (a === '--wasm') wasmPath = resolve(argv[++i])
    else if (a === '--opt-log') optLog = resolve(argv[++i])
    else if (a === '--deopt-log') deoptLog = resolve(argv[++i])
    else if (a === '--gc-log') gcLog = resolve(argv[++i])
    else if (a === '--stages') stagesPath = resolve(argv[++i])
    else if (a === '--limit') limit = Number(argv[++i])
    else if (a === '--format') format = argv[++i]
    else if (a === '--out') outPath = resolve(argv[++i])
    else throw new Error(`unknown option: ${a}`)
  }

  if (probe) {
    const res = probeV8Flags()
    const out = JSON.stringify(res, null, 2) + '\n'
    if (outPath) writeFileSync(outPath, out, 'utf8')
    else process.stdout.write(out)
    return
  }

  if (!profilePath) throw new Error('--profile <file.cpuprofile> (or --probe-flags) is required')
  const profile = JSON.parse(readFileSync(profilePath, 'utf8'))
  const symbolMap = generatedDir || splitDir || wasmPath
    ? buildSymbolMap({ generatedDir, splitDir, wasmPath })
    : null
  const optTrace = optLog ? parseV8OptTrace(readFileSync(optLog, 'utf8')) : null
  const deoptTrace = deoptLog ? parseV8DeoptTrace(readFileSync(deoptLog, 'utf8')) : null
  const gcTrace = gcLog ? parseV8GcTrace(readFileSync(gcLog, 'utf8')) : null
  const stageRanges = stagesPath ? JSON.parse(readFileSync(stagesPath, 'utf8')) : null

  const report = analyzeCpuProfileTree(profile, {
    limit,
    symbolMap,
    optTrace,
    deoptTrace,
    gcTrace,
    stageRanges,
  })
  const output = format === 'md' ? formatMarkdownReport(report) : JSON.stringify(report, null, 2) + '\n'
  if (outPath) writeFileSync(outPath, output, 'utf8')
  else process.stdout.write(output)
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  main()
}

export function analyzeStageAlignedProfile(
  profile,
  stageInput,
  { symbolMap = null, allowOverlap = false, expectedWorkerId = null, topN = 20 } = {},
) {
  const profileMeta = validateCpuProfile(profile)
  const { ranges, calibrated, boundary_rule } = validateAndNormalizeStageRanges(stageInput, profileMeta, {
    allowOverlap,
    expectedWorkerId,
  })
  const nodeMap = new Map()
  for (const n of profile.nodes) nodeMap.set(n.id, n)

  const stages = {}
  for (const r of ranges) {
    if (!stages[r.name]) {
      stages[r.name] = { name: r.name, total_us: 0, total_ms: 0, sample_count: 0 }
    }
  }

  let elapsedUs = 0
  let totalUs = 0
  let unattributedUs = 0
  let boundarySplitSamples = 0

  for (let i = 0; i < profile.samples.length; i++) {
    const dt = profile.timeDeltas[i] || 0
    const segStart = elapsedUs
    const segEnd = elapsedUs + dt
    elapsedUs = segEnd
    if (dt <= 0) continue
    totalUs += dt

    let matchedUs = 0
    let hitStages = 0
    for (const r of ranges) {
      const ovStart = Math.max(segStart, r.start_us)
      const ovEnd = Math.min(segEnd, r.end_us)
      if (ovEnd > ovStart) {
        const ov = ovEnd - ovStart
        stages[r.name].total_us += ov
        stages[r.name].sample_count += 1
        matchedUs += ov
        hitStages += 1
      }
    }
    if (hitStages > 1 || (hitStages === 1 && matchedUs < dt)) {
      boundarySplitSamples += 1
    }
    if (matchedUs < dt) {
      unattributedUs += dt - matchedUs
    }
  }

  for (const st of Object.values(stages)) {
    st.total_ms = Number((st.total_us / 1000).toFixed(4))
  }

  return {
    profile_meta: profileMeta,
    calibrated,
    boundary_rule,
    boundary_split_samples: boundarySplitSamples,
    total_us: totalUs,
    total_ms: Number((totalUs / 1000).toFixed(4)),
    unattributed_us: unattributedUs,
    unattributed_ms: Number((unattributedUs / 1000).toFixed(4)),
    stages,
  }
}
