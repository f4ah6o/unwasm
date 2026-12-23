// Phase 19 measurement-harness regression tests. Run with:
//   node --test tools/phase19/harness.test.mjs
import test from 'node:test'
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync, utimesSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { CONFIGS, DEFAULT_CONFIG_NAMES } from './configs.mjs'
import {
  classifyRecord,
  classifyRunFailure,
  parseBenchArgs,
  resolveRequestedConfigs,
  staleReportReason,
  ratio,
} from './lib.mjs'
import { diffFunctions, extractFunctionBlocks, inspectGeneratedDir, parseCliStats } from '../perf_compare/gen_stats.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const benchScript = join(here, 'bench_configs.mjs')

test('configs: mapping is complete and follows the --ssa-simplify contract', () => {
  for (const name of ['ref', 'loop-off', 'loop-guard', 'loop-unroll2', 'loop-unroll4', 'demand-i64', 'all']) {
    assert.ok(name in CONFIGS, `missing config ${name}`)
  }
  assert.deepEqual(CONFIGS.ref.args, [])
  assert.equal(CONFIGS.ref.role, 'reference')
  assert.equal(CONFIGS['loop-off'].role, 'control')
  const legacy = '--ssa-simplify=r01,r02,r03,r04,r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr'
  assert.deepEqual(CONFIGS['loop-off'].args, [legacy])
  assert.deepEqual(CONFIGS['loop-guard'].args, [legacy + ',loop-guard'])
  assert.deepEqual(CONFIGS['loop-unroll2'].args, [legacy + ',loop-guard,loop-unroll2'])
  assert.deepEqual(CONFIGS['loop-unroll4'].args, [legacy + ',loop-guard,loop-unroll4'])
  assert.deepEqual(CONFIGS['demand-i64'].args, ['--ssa-simplify=all,loop-guard,loop-unroll-adaptive,demand-i64'])
  assert.deepEqual(CONFIGS.all.args, ['--ssa-simplify=all,loop-guard,loop-unroll-adaptive,demand-i64'])
  assert.ok(!CONFIGS.all.args.join(',').includes('loop-unroll2'), 'all must not combine mutually exclusive unroll factors')
  for (const [name, cfg] of Object.entries(CONFIGS)) {
    if (name === 'ref') continue
    assert.equal(cfg.args.length, 1, `${name} uses one --ssa-simplify argument`)
    assert.match(cfg.args[0], /^--ssa-simplify=(all|r01)(,|$)/, `${name} lists legacy rules and optional explicit rules`)
    if (cfg.role !== 'control') {
      assert.ok(cfg.appliedRules.length > 0, `${name} must declare the CLI counters that prove it fired`)
    }
    for (const rule of cfg.appliedRules) {
      const enabled = cfg.args[0].split(',').slice(1)
      assert.ok(enabled.includes(rule), `${name}: applied rule ${rule} is not enabled by its args`)
    }
    assert.notEqual(cfg.role, 'reference')
  }
  assert.deepEqual(DEFAULT_CONFIG_NAMES, Object.keys(CONFIGS))
})

test('parseBenchArgs: accepts smoke options and rejects unknown/invalid values', () => {
  const o = parseBenchArgs(['--suite', 'simd', '--target', 'js', '--sets', '1', '--warmup', '1', '--iters', '2', '--js-modes', 'bundle,split', '--configs', 'ref,loop-guard', '--out-dir', 'x'])
  assert.equal(o.suite, 'simd')
  assert.equal(o.target, 'js')
  assert.equal(o.sets, 1)
  assert.equal(o.warmup, 1)
  assert.equal(o.iters, 2)
  assert.deepEqual(o.jsModes, ['bundle', 'split'])
  assert.deepEqual(o.configs, ['ref', 'loop-guard'])
  assert.throws(() => parseBenchArgs(['--bogus']), /Unknown argument/)
  assert.throws(() => parseBenchArgs(['--sets', '0']), /positive integer/)
  assert.throws(() => parseBenchArgs(['--iters', '1.5']), /positive integer/)
  assert.throws(() => parseBenchArgs(['--suite', 'nope']), /Unknown suite/)
  assert.throws(() => parseBenchArgs(['--target', 'nope']), /Unknown target/)
  assert.throws(() => parseBenchArgs(['--out-dir']), /requires a value/)
})

test('resolveRequestedConfigs: always includes ref first, dedups, rejects unknown names', () => {
  assert.deepEqual(resolveRequestedConfigs(['loop-guard', 'ref']), ['ref', 'loop-guard'])
  assert.deepEqual(resolveRequestedConfigs(['loop-guard']), ['ref', 'loop-guard'])
  assert.throws(() => resolveRequestedConfigs(['ref', 'not-a-config']), /Unknown config/)
})

test('parseCliStats: parses legacy + experimental keys, optional rejected, and rejects malformed counters', () => {
  const stdout = [
    'Generated 14 files in /tmp/gen (chunks=1, ssa_funcs=1, ssa_simplify=[r01=0,expr=3,demand-i64=7,loop-unroll4=2])',
    'extra: ssa_rejected=[loop-unroll4:too-large=2,demand-i64:unknown-use=5]',
  ].join('\n')
  const s = parseCliStats(stdout)
  assert.deepEqual(s.applied, { r01: 0, expr: 3, 'demand-i64': 7, 'loop-unroll4': 2 })
  assert.deepEqual(s.rejected, { 'loop-unroll4:too-large': 2, 'demand-i64:unknown-use': 5 })
  assert.equal(s.generated_files, 14)
  const noRejected = parseCliStats('ssa_simplify=[expr=3]')
  assert.deepEqual(noRejected.applied, { expr: 3 })
  assert.equal(noRejected.rejected, null)
  assert.equal(noRejected.generated_files, null)
  assert.equal(parseCliStats('ssa_simplify=[expr=3] ssa_rejected=[]').rejected, null)
  assert.equal(parseCliStats('nothing').applied, null)
  assert.throws(() => parseCliStats('ssa_simplify=[expr=x]'), /malformed ssa_simplify/)
  assert.throws(() => parseCliStats('ssa_rejected=[a=1,a=2]'), /malformed ssa_rejected key/)
})

test('extractFunctionBlocks/diffFunctions: identifies changed, added and removed functions', () => {
  const a = ['///|', 'pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {', '  return p_0', '}', '///|', 'fn helper() -> Int {', '  1', '}'].join('\n')
  const b = ['///|', 'pub fn f_0(rt : @rt.Runtime, p_0 : Int) -> Int {', '  return p_0 + 1', '}', '///|', 'fn helper() -> Int {', '  1', '}', '///|', 'pub fn f_2() -> Int {', '  2', '}'].join('\n')
  const fa = Object.fromEntries(extractFunctionBlocks(a).map((x) => [x.name, x.text]))
  const fb = Object.fromEntries(extractFunctionBlocks(b).map((x) => [x.name, x.text]))
  assert.deepEqual(Object.keys(fa), ['f_0', 'helper'])
  assert.deepEqual(Object.keys(fb), ['f_0', 'helper', 'f_2'])
  const ha = Object.fromEntries(Object.entries(fa).map(([k, v]) => [k, Buffer.from(v).toString('base64')]))
  const hb = Object.fromEntries(Object.entries(fb).map(([k, v]) => [k, Buffer.from(v).toString('base64')]))
  const d = diffFunctions(ha, hb)
  assert.deepEqual(d.changed, ['f_0'])
  assert.deepEqual(d.added, ['f_2'])
  assert.deepEqual(d.removed, [])
  assert.equal(d.changed_count, 2)
  assert.equal(diffFunctions(ha, ha).changed_count, 0)
})

test('inspectGeneratedDir: content hashes change only when generated files change', () => {
  const dir = mkdtempSync(join(tmpdir(), 'p19-gen-'))
  try {
    mkdirSync(join(dir, 'chunk_000'), { recursive: true })
    writeFileSync(join(dir, 'chunk_000', 'funcs.mbt'), '///|\npub fn f_0() -> Int {\n  1\n}\n')
    writeFileSync(join(dir, 'w2m_meta.json'), '{"a":1}\n')
    const a = inspectGeneratedDir(dir)
    const a2 = inspectGeneratedDir(dir)
    assert.equal(a.gen_sha256, a2.gen_sha256)
    assert.equal(a.gen_file_count, 2)
    assert.deepEqual(Object.keys(a.gen_functions), ['f_0'])
    assert.deepEqual(Object.keys(a.gen_chunk_functions), ['f_0'])
    writeFileSync(join(dir, 'chunk_000', 'funcs.mbt'), '///|\npub fn f_0() -> Int {\n  2\n}\n')
    const b = inspectGeneratedDir(dir)
    assert.notEqual(a.gen_sha256, b.gen_sha256)
    assert.notEqual(a.gen_functions.f_0, b.gen_functions.f_0)
    assert.equal(a.gen_files['w2m_meta.json'], b.gen_files['w2m_meta.json'])
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
})

test('staleReportReason: rejects old, mislabeled, or wrong-args reports', () => {
  const report = { env: { config_label: 'loop-guard', extra_args: ['--ssa-simplify=all,loop-guard'] }, records: [{ config_label: 'loop-guard', extra_args: ['--ssa-simplify=all,loop-guard'] }] }
  const base = { report, name: 'loop-guard', args: ['--ssa-simplify=all,loop-guard'], startedMs: 1000, mtimeMs: 1500 }
  assert.equal(staleReportReason(base), null)
  assert.match(staleReportReason({ ...base, mtimeMs: 500 }), /stale/)
  assert.equal(staleReportReason({ ...base, mtimeMs: 500, toleranceMs: 1000 }), null)
  assert.match(staleReportReason({ ...base, name: 'ref', args: [] }), /config_label/)
  assert.match(staleReportReason({ ...base, args: ['--ssa-simplify=all,loop-unroll2'] }), /extra_args/)
  assert.match(staleReportReason({ ...base, report: { env: report.env } }), /missing records/)
  assert.match(staleReportReason({ ...base, mtimeMs: 999999, nowMs: 1000 }), /future/)
})

test('classifyRunFailure: unknown flags/rules are unsupported, other failures are errors', () => {
  assert.equal(classifyRunFailure("error: unknown option --demand-i64\nUsage: ..."), 'unsupported')
  assert.equal(classifyRunFailure("error: unknown --ssa-simplify rule 'loop-guard'"), 'unsupported')
  assert.equal(classifyRunFailure('Correctness mismatch on arith(1): current returned 0'), 'error')
  assert.equal(classifyRunFailure('spawnSync moon ENOENT'), 'error')
})

function mkRecord(over = {}) {
  return {
    workload: 'arith',
    target: 'js',
    label: 'js_bundle',
    checksum: 42,
    run_ms_median: 10,
    gen_sha256: 'g1',
    artifact_sha256: 'a1',
    gen_functions: { f_0: 'h1' },
    cli: { applied: { expr: 3 }, rejected: null, generated_files: 14 },
    ...over,
  }
}

test('classifyRecord: no_effect, applied_zero, checksum mismatch and missing evidence are never valid', () => {
  const ref = mkRecord()
  const args = { configName: 'loop-guard', role: 'candidate', appliedRules: ['loop-guard'], refRecord: ref, originalChecksum: 42 }
  // Identical generated artifacts => no_effect even if a counter claims >0.
  const noEffect = classifyRecord({ ...args, record: mkRecord({ cli: { applied: { 'loop-guard': 2 }, rejected: null } }) })
  assert.equal(noEffect.status, 'no_effect')
  assert.equal(noEffect.valid, false)
  // Changed artifacts but the expected rule counter is explicitly zero.
  const zero = classifyRecord({ ...args, record: mkRecord({ gen_sha256: 'g2', cli: { applied: { expr: 3, 'loop-guard': 0 }, rejected: { 'loop-guard:not-counted': 1 } } }) })
  assert.equal(zero.status, 'applied_zero')
  assert.equal(zero.valid, false)
  assert.equal(zero.evidence, 'expected_rule_applied_zero')
  assert.deepEqual(zero.rejected, { 'loop-guard:not-counted': 1 })
  // Runtime checksum disagrees with original Wasm.
  const mismatch = classifyRecord({ ...args, record: mkRecord({ gen_sha256: 'g2', checksum: 43, cli: { applied: { 'loop-guard': 2 }, rejected: null } }) })
  assert.equal(mismatch.status, 'checksum_mismatch')
  assert.equal(mismatch.valid, false)
  // Old runner without artifact observation.
  const missing = classifyRecord({ ...args, record: mkRecord({ gen_sha256: null }) })
  assert.equal(missing.status, 'missing_observation')
  assert.equal(missing.valid, false)
  // Missing ref record.
  assert.equal(classifyRecord({ ...args, refRecord: null, record: mkRecord({ gen_sha256: 'g2' }) }).status, 'missing_reference')
})

test('classifyRecord: effective requires artifact diff and positive reported counter (or unreported counter)', () => {
  const ref = mkRecord()
  const base = { configName: 'loop-guard', role: 'candidate', appliedRules: ['loop-guard'], refRecord: ref, originalChecksum: 42 }
  const eff = classifyRecord({
    ...base,
    record: mkRecord({ gen_sha256: 'g2', artifact_sha256: 'a2', gen_functions: { f_0: 'h2', f_1: 'h9' }, cli: { applied: { expr: 3, 'loop-guard': 4 }, rejected: { 'loop-guard:too-large': 2 } } }),
  })
  assert.equal(eff.status, 'effective')
  assert.equal(eff.valid, true)
  assert.equal(eff.evidence, 'applied_and_artifact_diff')
  assert.equal(eff.gen_changed_vs_ref, true)
  assert.equal(eff.artifact_changed_vs_ref, true)
  assert.deepEqual(eff.changed_functions.changed, ['f_0'])
  assert.deepEqual(eff.changed_functions.added, ['f_1'])
  assert.deepEqual(eff.expected_applied, { 'loop-guard': 4 })
  assert.deepEqual(eff.rejected, { 'loop-guard:too-large': 2 })
  // CLI does not report the experimental key yet: diff is the evidence, marked separately.
  const diffOnly = classifyRecord({ ...base, record: mkRecord({ gen_sha256: 'g2', cli: { applied: { expr: 3 }, rejected: null } }) })
  assert.equal(diffOnly.status, 'effective')
  assert.equal(diffOnly.evidence, 'artifact_diff_only')
  assert.equal(diffOnly.expected_applied, null)
  // Same generated sources but a different final artifact alone is not an effect.
  const artifactOnly = classifyRecord({ ...base, record: mkRecord({ gen_sha256: 'g1', artifact_sha256: 'a2', cli: { applied: { 'loop-guard': 4 }, rejected: null } }) })
  assert.equal(artifactOnly.status, 'no_effect')
  assert.equal(artifactOnly.artifact_changed_vs_ref, true)
})

test('classifyRecord: control configs are observed but never valid improvements; ref/original are baselines', () => {
  const ref = mkRecord()
  const ctrl = classifyRecord({
    configName: 'loop-off',
    role: 'control',
    appliedRules: ['loop-off'],
    refRecord: ref,
    originalChecksum: 42,
    record: mkRecord({ gen_sha256: 'g9', cli: { applied: { 'loop-off': 1 }, rejected: null } }),
  })
  assert.equal(ctrl.status, 'control_effective')
  assert.equal(ctrl.valid, false)
  assert.equal(classifyRecord({ configName: 'ref', role: 'reference', appliedRules: [], refRecord: ref, record: ref }).status, 'reference')
  const orig = mkRecord({ label: 'original_wasm', gen_sha256: null, cli: null })
  assert.equal(classifyRecord({ configName: 'ref', role: 'reference', appliedRules: [], record: orig, refRecord: null }).status, 'original')
  assert.equal(ratio(8, 10), 0.8)
  assert.equal(ratio(8, null), null)
})

// ---- end-to-end orchestration against a fake runner (no moon build needed) ----
const FAKE_RUNNER = `import { writeFileSync } from 'node:fs'
const a = process.argv.slice(2)
let label = null, out = null
const extras = []
for (let i = 0; i < a.length; i++) {
  if (a[i] === '--label') label = a[++i]
  else if (a[i] === '--out') out = a[++i]
  else if (a[i] === '--extra') extras.push(a[++i])
}
const extra = extras.join(',')
if (extra.includes('demand-i64')) {
  process.stderr.write("error: unknown --ssa-simplify rule 'demand-i64'\\n")
  process.exit(1)
}
if (extra.includes('stack-sroa')) {
  // simulate a runner that wrote a mislabeled stale report for another config
  writeFileSync(out, JSON.stringify({ env: { config_label: 'ref', extra_args: [] }, records: [] }))
  process.exit(0)
}
let gen = 'g-ref', applied = { expr: 3 }, rejected = null, fn = 'h1', median = 10, artifact = 'a-ref'
if (extra.includes('loop-unroll4')) { gen = 'g-u4'; applied = { expr: 3 }; fn = 'h4'; artifact = 'a-u4'; median = 9 }
else if (extra.includes('loop-unroll2')) { gen = 'g-ref'; applied = { expr: 3, 'loop-unroll2': 0 }; fn = 'h1'; artifact = 'a-ref' }
else if (extra.includes('loop-guard')) { gen = 'g-guard'; applied = { expr: 3, 'loop-guard': 4 }; rejected = { 'loop-guard:too-large': 2 }; fn = 'h2'; median = 8; artifact = 'a-guard' }
else if (extra.startsWith('--ssa-simplify=r01')) { gen = 'g-off'; applied = { expr: 3 }; fn = 'h3'; artifact = 'a-off' }
else if (extra.includes('demand-i64')) { gen = 'g-dem'; applied = { expr: 3, 'demand-i64': 2 }; fn = 'h5' }
else if (extra.includes('stack-sroa')) { gen = 'g-sroa'; applied = { expr: 3, 'stack-sroa': 0 }; fn = 'h6' }
const recs = [
  { workload: 'arith', target: 'js', label: 'original_wasm', checksum: 42, run_ms_median: 5, gen_sha256: null, artifact_sha256: 'wasm-sha', cli: null, config_label: label, extra_args: extras },
  { workload: 'arith', target: 'js', label: 'js_bundle', checksum: 42, run_ms_median: median, bytes: 100, gzip_bytes: 50, mbt_bytes: 200, transpile_ms: 1.5, gen_sha256: gen, artifact_sha256: artifact, gen_functions: { f_0: fn, lib: 'same' }, gen_chunk_functions: { f_0: fn }, cli: { applied, rejected, generated_files: 14 }, config_label: label, extra_args: extras },
]
writeFileSync(out, JSON.stringify({ env: { timestamp_utc: new Date().toISOString(), node: process.version, v8: process.versions.v8, moon: 'fake', head_sha: 'deadbeef', loadavg_start: [0, 0, 0], loadavg_end: [0, 0, 0], config_label: label, extra_args: extras }, records: recs }))
`

test('bench_configs end-to-end: aggregates statuses, ratios and function diffs; unsupported runs do not abort', () => {
  const repo = mkdtempSync(join(tmpdir(), 'p19-fake-repo-'))
  const outDir = join(repo, 'out')
  try {
    mkdirSync(join(repo, 'tools', 'perf_compare'), { recursive: true })
    writeFileSync(join(repo, 'tools', 'perf_compare', 'run.mjs'), FAKE_RUNNER)
    const r = spawnSync(
      process.execPath,
      [benchScript, '--repo', repo, '--out-dir', outDir, '--configs', 'loop-off,loop-guard,loop-unroll2,loop-unroll4,demand-i64', '--sets', '1', '--warmup', '1', '--iters', '2'],
      { encoding: 'utf8' },
    )
    assert.equal(r.status, 0, r.stderr + r.stdout)
    const summary = JSON.parse(readFileSync(join(outDir, 'summary.json'), 'utf8'))
    const statusOf = (config) => summary.records.find((x) => x.config === config && x.label === 'js_bundle')
    assert.equal(statusOf('ref').status, 'reference')
    assert.equal(statusOf('loop-off').status, 'control_effective')
    assert.equal(statusOf('loop-off').valid, false)
    const guard = statusOf('loop-guard')
    assert.equal(guard.status, 'effective')
    assert.equal(guard.valid, true)
    assert.deepEqual(guard.changed_functions.changed, ['f_0'])
    assert.deepEqual(guard.changed_chunk_functions.changed, ['f_0'])
    assert.deepEqual(guard.changed_functions.added, [])
    assert.deepEqual(guard.rejected, { 'loop-guard:too-large': 2 })
    assert.equal(guard.ratio_vs_ref, 0.8)
    assert.equal(guard.ratio_vs_original, 8 / 5)
    assert.equal(statusOf('loop-unroll2').status, 'no_effect')
    assert.equal(statusOf('loop-unroll2').valid, false)
    const u4 = statusOf('loop-unroll4')
    assert.equal(u4.status, 'effective')
    assert.equal(u4.evidence, 'artifact_diff_only')
    const cfg = Object.fromEntries(summary.configs.map((c) => [c.name, c]))
    assert.equal(cfg['demand-i64'].status, 'unsupported')
    assert.deepEqual(cfg['loop-guard'].args, ['--ssa-simplify=r01,r02,r03,r04,r05,constprop,cse,dce,range,load-fwd,store-elim,licm,addr,bce,expr,loop-guard'])
    const tsv = readFileSync(join(outDir, 'summary.tsv'), 'utf8').trim().split('\n')
    const header = tsv[0].split('\t')
    for (const col of ['status', 'valid', 'applied', 'rejected', 'changed_functions', 'gen_sha256', 'ratio_vs_ref']) assert.ok(header.includes(col), col)
    assert.ok(readFileSync(join(outDir, 'configs.tsv'), 'utf8').includes('unsupported'))
    // --strict must fail when a requested candidate is unsupported.
    const strictOut = join(repo, 'strict')
    const rs = spawnSync(process.execPath, [benchScript, '--repo', repo, '--out-dir', strictOut, '--configs', 'loop-guard,demand-i64', '--strict'], { encoding: 'utf8' })
    assert.notEqual(rs.status, 0)
  } finally {
    rmSync(repo, { recursive: true, force: true })
  }
})
