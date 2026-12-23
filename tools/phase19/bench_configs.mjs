// Phase 19: run tools/perf_compare/run.mjs once per optimization configuration
// and aggregate machine-readable evidence.
//
// Usage (smoke):
//   node tools/phase19/bench_configs.mjs --suite all --target js \
//     --sets 1 --warmup 1 --iters 2 --out-dir .local/phase19-r2/a/smoke
// Usage (full):
//   node tools/phase19/bench_configs.mjs --suite all --target js \
//     --js-modes bundle,split,lazy --sets 3 --warmup 15 --iters 30 \
//     --out-dir .local/phase19-r2/a/perf
//   node tools/phase19/bench_configs.mjs --list-configs
//
// Outputs under --out-dir:
//   <config>.json / <config>.tsv : raw run.mjs report for one configuration
//   <config>.log                 : captured runner stdout/stderr and exit status
//   summary.json                 : all records + per-config status + evidence
//   summary.tsv                  : flat table of the same records
//   configs.tsv                  : configuration table and run status
//
// A configuration is never reported as an improvement unless run.mjs exited 0
// with a fresh report for that exact config, the generated artifacts differ
// from `ref` (SHA-256), and no reported expected rule counter is zero.
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { cpus, loadavg, platform, arch } from 'node:os'
import { join, resolve } from 'node:path'
import { describeConfigs, getConfig } from './configs.mjs'
import {
  classifyRecord,
  classifyRunFailure,
  isOriginalRecord,
  parseBenchArgs,
  ratio,
  resolveRequestedConfigs,
  staleReportReason,
} from './lib.mjs'

const argv = process.argv.slice(2)
if (argv.includes('--list-configs')) {
  process.stdout.write(JSON.stringify(describeConfigs(), null, 2) + '\n')
  process.exit(0)
}

const opts = parseBenchArgs(argv)
const repoRoot = resolve(opts.repo)
const outDir = resolve(opts.outDir)
const runner = join(repoRoot, 'tools/perf_compare/run.mjs')
const configNames = resolveRequestedConfigs(opts.configs)
mkdirSync(outDir, { recursive: true })

const harnessEnv = {
  timestamp_utc: new Date().toISOString(),
  node: process.version,
  v8: process.versions.v8,
  platform: platform(),
  arch: arch(),
  cpu_model: cpus()[0]?.model ?? 'unknown',
  cpu_count: cpus().length,
  loadavg_start: loadavg(),
  repo: repoRoot,
  options: opts,
  resolved_configs: configNames,
}

const runs = []
for (const name of configNames) {
  const cfg = getConfig(name)
  const jsonPath = join(outDir, `${name}.json`)
  const tsvPath = join(outDir, `${name}.tsv`)
  const logPath = join(outDir, `${name}.log`)
  // Remove any previous report first so a failed run can never be mistaken
  // for a successful one via an old artifact.
  rmSync(jsonPath, { force: true })
  rmSync(tsvPath, { force: true })
  const args = [
    runner,
    '--no-baseline',
    '--suite',
    opts.suite,
    '--target',
    opts.target,
    '--sets',
    String(opts.sets),
    '--warmup',
    String(opts.warmup),
    '--iters',
    String(opts.iters),
    '--label',
    name,
    '--out',
    jsonPath,
    '--tsv',
    tsvPath,
  ]
  if (opts.jsModes) args.push('--js-modes', opts.jsModes.join(','))
  for (const extra of cfg.args) args.push('--extra', extra)

  console.log(`[phase19] config=${name} role=${cfg.role} args=${JSON.stringify(cfg.args)}`)
  const startedMs = Date.now()
  const r = spawnSync(process.execPath, args, { cwd: repoRoot, encoding: 'utf8', maxBuffer: 256 * 1024 * 1024 })
  const combined = `${r.stdout ?? ''}\n${r.stderr ?? ''}`
  writeFileSync(
    logPath,
    `$ node ${args.map((a) => JSON.stringify(a)).join(' ')}\n[exit ${r.status}] [signal ${r.signal}]\n--- stdout ---\n${r.stdout ?? ''}\n--- stderr ---\n${r.stderr ?? ''}\n`,
  )
  const run = { name, role: cfg.role, args: [...cfg.args], appliedRules: [...cfg.appliedRules], description: cfg.description, status: 'ok', detail: null, report: null }
  if (r.error) {
    run.status = 'error'
    run.detail = `spawn failed: ${r.error.message}`
  } else if (r.status !== 0) {
    run.status = classifyRunFailure(combined)
    const diagnostics = combined
      .split(/\r?\n/)
      .map((s) => s.trim())
      .filter((s) => /^error:/i.test(s))
    run.detail = `runner exit ${r.status}: ${diagnostics.length ? diagnostics.slice(0, 3).join(' | ') : lastLines(combined, 6)}`
  } else if (!existsSync(jsonPath)) {
    run.status = 'error'
    run.detail = 'runner exited 0 but wrote no JSON report'
  } else {
    let report = null
    let parseError = null
    try {
      report = JSON.parse(readFileSync(jsonPath, 'utf8'))
    } catch (e) {
      parseError = e
    }
    if (!report) {
      run.status = 'error'
      run.detail = `unreadable JSON report: ${parseError?.message}`
    } else {
      const mtimeMs = statSync(jsonPath).mtimeMs
      const reason = staleReportReason({
        report,
        name,
        args: cfg.args,
        startedMs,
        mtimeMs,
        nowMs: Date.now(),
        toleranceMs: 2000,
      })
      if (reason) {
        run.status = 'error'
        run.detail = reason
      } else {
        run.report = report
      }
    }
  }
  runs.push(run)
  console.log(`[phase19] config=${name} run_status=${run.status}${run.detail ? ` detail=${run.detail.split('\n')[0]}` : ''}`)
}

// ---- aggregate records against ref ----
const raw = []
for (const run of runs) {
  if (!run.report) continue
  for (const rec of run.report.records) raw.push({ config: run.name, rec })
}
const originalByTargetWorkload = new Map()
const refByKey = new Map()
for (const { config, rec } of raw) {
  const key = `${rec.target}|${rec.workload}|${rec.label}`
  if (isOriginalRecord(rec)) {
    if (!originalByTargetWorkload.has(`${rec.target}|${rec.workload}`)) {
      originalByTargetWorkload.set(`${rec.target}|${rec.workload}`, rec)
    }
  } else if (config === 'ref') {
    refByKey.set(key, rec)
  }
}

const records = []
for (const { config, rec } of raw) {
  const cfg = getConfig(config)
  const original = originalByTargetWorkload.get(`${rec.target}|${rec.workload}`) ?? null
  const key = `${rec.target}|${rec.workload}|${rec.label}`
  const refRec = isOriginalRecord(rec) ? null : refByKey.get(key) ?? null
  const cls = classifyRecord({
    configName: config,
    role: cfg.role,
    appliedRules: cfg.appliedRules,
    record: rec,
    refRecord: refRec,
    originalChecksum: original?.checksum ?? null,
  })
  const out = {
    ...rec,
    ...cls,
    role: cfg.role,
    // run.mjs verifies verifyArgs against original Wasm before timing and
    // checks the runtime checksum on every iteration; a report exists only
    // when all of that passed for this configuration.
    output_verified: true,
    extra_args: [...cfg.args],
    ref_gen_sha256: refRec?.gen_sha256 ?? null,
    ref_run_ms_median: refRec?.run_ms_median ?? null,
    ratio_vs_ref: isOriginalRecord(rec) ? null : ratio(rec.run_ms_median, refRec?.run_ms_median ?? null),
    ratio_vs_original: ratio(rec.run_ms_median, original?.run_ms_median ?? null),
    report: `${config}.json`,
  }
  records.push(out)
}

for (const run of runs) {
  const counts = {}
  for (const rec of records) {
    if (rec.config === run.name && !isOriginalRecord(rec)) counts[rec.status] = (counts[rec.status] ?? 0) + 1
  }
  run.record_statuses = counts
}

// ---- summary.json ----
const summary = {
  env: { ...harnessEnv, loadavg_end: loadavg() },
  configs: runs.map(({ report, ...meta }) => ({
    ...meta,
    runner_env: report?.env
      ? {
          timestamp_utc: report.env.timestamp_utc,
          node: report.env.node,
          v8: report.env.v8,
          moon: report.env.moon,
          head_sha: report.env.head_sha,
          loadavg_start: report.env.loadavg_start,
          loadavg_end: report.env.loadavg_end,
        }
      : null,
  })),
  records,
}
writeFileSync(join(outDir, 'summary.json'), JSON.stringify(summary, null, 2) + '\n')

// ---- summary.tsv ----
const cols = [
  'config',
  'role',
  'target',
  'workload',
  'kind',
  'label',
  'status',
  'valid',
  'output_verified',
  'evidence',
  'applied',
  'expected_applied',
  'rejected',
  'gen_changed_vs_ref',
  'artifact_changed_vs_ref',
  'changed_function_count',
  'changed_functions',
  'added_functions',
  'removed_functions',
  'changed_chunk_functions',
  'added_chunk_functions',
  'removed_chunk_functions',
  'mbt_bytes',
  'mbt_gzip_bytes',
  'gen_bytes',
  'gen_file_count',
  'bytes',
  'gzip_bytes',
  'transpile_ms',
  'build_ms',
  'instantiate_ms',
  'run_ms_median',
  'run_ms_p95',
  'run_ms_iqr',
  'samples',
  'ratio_vs_original',
  'ratio_vs_ref',
  'checksum',
  'gen_sha256',
  'artifact_sha256',
]
const cell = (v) => {
  if (v === null || v === undefined) return ''
  if (typeof v === 'object') return JSON.stringify(v)
  return String(v)
}
const lines = [cols.join('\t')]
for (const r of records) {
  const cf = r.changed_functions
  const ccf = r.changed_chunk_functions
  const row = {
    ...r,
    changed_function_count: cf ? cf.changed_count : '',
    changed_functions: cf ? cf.changed.join(',') : '',
    added_functions: cf ? cf.added.join(',') : '',
    removed_functions: cf ? cf.removed.join(',') : '',
    changed_chunk_functions: ccf ? ccf.changed.join(',') : '',
    added_chunk_functions: ccf ? ccf.added.join(',') : '',
    removed_chunk_functions: ccf ? ccf.removed.join(',') : '',
  }
  lines.push(cols.map((k) => cell(row[k])).join('\t'))
}
writeFileSync(join(outDir, 'summary.tsv'), lines.join('\n') + '\n')

const cfgLines = ['config\trole\targs\tapplied_rules\trun_status\tdetail\trecord_statuses']
for (const run of runs) {
  cfgLines.push(
    [
      run.name,
      run.role,
      run.args.join(' '),
      run.appliedRules.join(','),
      run.status,
      run.detail ?? '',
      JSON.stringify(run.record_statuses ?? {}),
    ]
      .map((s) => String(s).replace(/[\t\r\n]+/g, ' '))
      .join('\t'),
  )
}
writeFileSync(join(outDir, 'configs.tsv'), cfgLines.join('\n') + '\n')

// ---- console summary ----
for (const r of records) {
  if (r.kind === 'original') continue
  console.log(
    `[phase19] ${r.config} ${r.target}/${r.workload}/${r.label} status=${r.status} valid=${r.valid} changed_funcs=${r.changed_functions?.changed_count ?? '?'} gen_changed=${r.gen_changed_vs_ref} vs_ref=${r.ratio_vs_ref == null ? '-' : r.ratio_vs_ref.toFixed(3)}x vs_orig=${r.ratio_vs_original == null ? '-' : r.ratio_vs_original.toFixed(3)}x`,
  )
}
console.log(`[phase19] wrote ${join(outDir, 'summary.json')}`)
console.log(`[phase19] wrote ${join(outDir, 'summary.tsv')}`)
console.log(`[phase19] wrote ${join(outDir, 'configs.tsv')}`)

let strictFailure = false
for (const run of runs) {
  if (run.status !== 'ok') strictFailure = true
}
for (const r of records) {
  if (r.role === 'candidate' && r.kind === 'candidate' && r.status !== 'effective') strictFailure = true
}
if (opts.strict && strictFailure) {
  console.error('[phase19] --strict: at least one configuration failed or was not effective')
  process.exit(1)
}

function lastLines(text, n) {
  return String(text)
    .trim()
    .split(/\r?\n/)
    .slice(-n)
    .join(' | ')
}
