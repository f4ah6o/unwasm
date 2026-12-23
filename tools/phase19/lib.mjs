// Pure helpers for the Phase 19 benchmark orchestrator. Kept free of process
// spawning so node:test can exercise classification rules directly.
import { CONFIGS, DEFAULT_CONFIG_NAMES, getConfig } from './configs.mjs'
import { diffFunctions } from '../perf_compare/gen_stats.mjs'

export function parseBenchArgs(argv) {
  const opts = {
    suite: 'all',
    target: 'js',
    jsModes: null,
    sets: 3,
    warmup: 15,
    iters: 30,
    outDir: '.local/phase19/perf',
    configs: [...DEFAULT_CONFIG_NAMES],
    repo: '.',
    strict: false,
  }
  const need = (i, flag) => {
    if (i + 1 >= argv.length) throw new Error(`${flag} requires a value`)
    return argv[i + 1]
  }
  const positiveInt = (value, flag) => {
    if (!/^[1-9]\d*$/.test(value)) throw new Error(`${flag} requires a positive integer, got ${JSON.stringify(value)}`)
    return Number(value)
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--suite') opts.suite = need(i++, a)
    else if (a === '--target') opts.target = need(i++, a)
    else if (a === '--js-modes') opts.jsModes = need(i++, a).split(',').filter(Boolean)
    else if (a === '--sets') opts.sets = positiveInt(need(i++, a), a)
    else if (a === '--warmup') opts.warmup = positiveInt(need(i++, a), a)
    else if (a === '--iters') opts.iters = positiveInt(need(i++, a), a)
    else if (a === '--out-dir') opts.outDir = need(i++, a)
    else if (a === '--repo') opts.repo = need(i++, a)
    else if (a === '--configs') opts.configs = need(i++, a).split(',').map((s) => s.trim()).filter(Boolean)
    else if (a === '--strict') opts.strict = true
    else throw new Error(`Unknown argument: ${a}`)
  }
  if (!['core4', 'simd', 'all'].includes(opts.suite)) throw new Error(`Unknown suite: ${opts.suite}`)
  if (!['wasm', 'js', 'both'].includes(opts.target)) throw new Error(`Unknown target: ${opts.target}`)
  if (opts.jsModes && opts.jsModes.length === 0) throw new Error('--js-modes requires at least one mode')
  if (opts.configs.length === 0) throw new Error('--configs requires at least one name')
  return opts
}

// `ref` is always needed as the comparison baseline; prepend it when omitted
// and reject unknown names instead of silently skipping them.
export function resolveRequestedConfigs(names) {
  for (const name of names) getConfig(name)
  const out = []
  for (const name of ['ref', ...names]) {
    if (!out.includes(name)) out.push(name)
  }
  return out
}

export function configArgsEqual(a, b) {
  return Array.isArray(a) && Array.isArray(b) && a.length === b.length && a.every((v, i) => v === b[i])
}

// Detect a report that was left over from another run/config. Returns null
// when the report is fresh and belongs to this invocation.
export function staleReportReason({ report, name, args, startedMs, mtimeMs, nowMs, toleranceMs = 0 }) {
  if (!report || typeof report !== 'object' || !Array.isArray(report.records)) return 'report is missing records'
  if (mtimeMs < startedMs - toleranceMs) return 'report mtime predates this invocation (stale artifact)'
  if (nowMs !== undefined && mtimeMs > nowMs + 1000) return 'report mtime is in the future'
  const env = report.env ?? {}
  if (env.config_label !== name) return `report config_label ${JSON.stringify(env.config_label)} != ${JSON.stringify(name)}`
  if (!configArgsEqual(env.extra_args, args)) {
    return `report extra_args ${JSON.stringify(env.extra_args)} != ${JSON.stringify(args)}`
  }
  for (const rec of report.records) {
    if (rec.config_label !== name) return `record config_label ${JSON.stringify(rec.config_label)} != ${JSON.stringify(name)}`
    if (!configArgsEqual(rec.extra_args, args)) return `record extra_args ${JSON.stringify(rec.extra_args)} != ${JSON.stringify(args)}`
  }
  return null
}

const UNSUPPORTED_PATTERNS = [
  /unknown option\s+--/i,
  /unknown --ssa-simplify rule/i,
  /unrecognized option/i,
  /unexpected argument/i,
]

// A non-zero exit caused by an unknown flag/rule is `unsupported`, not a
// generic crash. Anything else stays `error` and is never treated as usable.
export function classifyRunFailure(outputText) {
  const text = String(outputText ?? '')
  return UNSUPPORTED_PATTERNS.some((re) => re.test(text)) ? 'unsupported' : 'error'
}

export function isOriginalRecord(rec) {
  return rec.label === 'original' || rec.label === 'original_wasm'
}

// Classify one record against the `ref` record for the same workload/target/
// label. Never reports an improvement when:
// - the generated artifacts are byte-identical to ref (`no_effect`),
// - a reported expected rule counter is zero for every expected rule while the
//   artifacts differ (`applied_zero`),
// - runtime checksums disagree (`checksum_mismatch`),
// - observations are missing (`missing_observation`).
export function classifyRecord({ configName, role, appliedRules, record, refRecord, originalChecksum }) {
  const base = {
    config: configName,
    kind: isOriginalRecord(record) ? 'original' : 'candidate',
    applied: record.cli?.applied ?? null,
    rejected: record.cli?.rejected ?? null,
    applied_rules_expected: [...appliedRules],
  }
  if (base.kind === 'original') return { ...base, status: 'original', valid: false, evidence: 'original_wasm' }
  if (role === 'reference' || configName === 'ref') {
    return {
      ...base,
      status: 'reference',
      valid: false,
      evidence: 'reference',
      changed_functions: { changed: [], added: [], removed: [], changed_count: 0 },
      changed_chunk_functions: { changed: [], added: [], removed: [], changed_count: 0 },
      gen_changed_vs_ref: false,
      artifact_changed_vs_ref: false,
    }
  }
  if (!refRecord || isOriginalRecord(refRecord)) {
    return { ...base, status: 'missing_reference', valid: false, evidence: 'missing_ref_record' }
  }
  if (originalChecksum != null && record.checksum !== originalChecksum) {
    return { ...base, status: 'checksum_mismatch', valid: false, evidence: 'runtime_checksum_differs_from_original' }
  }
  const refGen = refRecord.gen_sha256 ?? null
  const gen = record.gen_sha256 ?? null
  if (!refGen || !gen) {
    return { ...base, status: 'missing_observation', valid: false, evidence: 'runner did not report gen_sha256' }
  }
  const genChanged = gen !== refGen
  const artifactChanged =
    refRecord.artifact_sha256 && record.artifact_sha256 ? refRecord.artifact_sha256 !== record.artifact_sha256 : null
  const changedFunctions = diffFunctions(refRecord.gen_functions ?? null, record.gen_functions ?? null)
  const changedChunkFunctions = diffFunctions(refRecord.gen_chunk_functions ?? null, record.gen_chunk_functions ?? null)
  const common = {
    ...base,
    gen_changed_vs_ref: genChanged,
    artifact_changed_vs_ref: artifactChanged,
    changed_functions: changedFunctions,
    changed_chunk_functions: changedChunkFunctions,
  }
  if (!genChanged) {
    return { ...common, status: 'no_effect', valid: false, evidence: 'generated_artifacts_identical_to_ref' }
  }
  const applied = base.applied
  let evidence
  let expectedReported = null
  let expectedZero = false
  if (!applied || appliedRules.length === 0) {
    evidence = 'artifact_diff_only'
  } else {
    expectedReported = {}
    for (const key of appliedRules) {
      if (Object.prototype.hasOwnProperty.call(applied, key)) expectedReported[key] = applied[key]
    }
    const reportedKeys = Object.keys(expectedReported)
    if (reportedKeys.length === 0) {
      evidence = 'artifact_diff_only'
      expectedReported = null
    } else if (reportedKeys.some((k) => expectedReported[k] > 0)) {
      evidence = 'applied_and_artifact_diff'
    } else {
      expectedZero = true
      evidence = 'expected_rule_applied_zero'
    }
  }
  const extra = { ...common, expected_applied: expectedReported }
  if (expectedZero) {
    return { ...extra, status: 'applied_zero', valid: false, evidence }
  }
  if (role === 'control') {
    return { ...extra, status: 'control_effective', valid: false, evidence }
  }
  if (role !== 'candidate') {
    return { ...extra, status: 'error', valid: false, evidence: `unknown role ${JSON.stringify(role)}` }
  }
  return { ...extra, status: 'effective', valid: true, evidence }
}

export function ratio(candidate, base) {
  return typeof candidate === 'number' && typeof base === 'number' && base > 0 ? candidate / base : null
}

export function knownConfigNames() {
  return Object.keys(CONFIGS)
}
