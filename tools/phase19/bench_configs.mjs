// Phase 19: run the existing perf_compare harness under each experimental
// optimization configuration and aggregate the medians.
//
// Usage:
//   node tools/phase19/bench_configs.mjs --suite all --target wasm \
//     --out-dir .local/phase19/perf [--sets 3 --warmup 15 --iters 30]
//   node tools/phase19/bench_configs.mjs --configs ref,demand
//
// The harness keeps original Wasm, REF (default all 15 rules), each single
// system and all-ON in separate JSON files. No timing data is synthesized.
import { spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs'
import { join, resolve } from 'node:path'

const CONFIGS = {
  ref: '',
  demand: 'all,demand',
  'alias-mem': 'all,alias-mem',
  'stack-sroa': 'all,stack-sroa',
  'loop-bce': 'all,loop-bce',
  unroll: 'all,unroll',
  all: 'all,demand,alias-mem,stack-sroa,loop-bce,unroll',
  'minus-a': 'all,alias-mem,stack-sroa,loop-bce,unroll',
  'minus-b': 'all,demand,loop-bce,unroll',
  'minus-c': 'all,demand,alias-mem,stack-sroa',
}

function parseArgs(argv) {
  const opts = { suite: 'all', target: 'wasm', sets: 3, warmup: 15, iters: 30, outDir: '.local/phase19/perf', configs: Object.keys(CONFIGS) }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--suite') opts.suite = argv[++i]
    else if (a === '--target') opts.target = argv[++i]
    else if (a === '--sets') opts.sets = Number(argv[++i])
    else if (a === '--warmup') opts.warmup = Number(argv[++i])
    else if (a === '--iters') opts.iters = Number(argv[++i])
    else if (a === '--out-dir') opts.outDir = argv[++i]
    else if (a === '--configs') opts.configs = argv[++i].split(',').filter(Boolean)
    else throw new Error(`Unknown argument: ${a}`)
  }
  return opts
}

const opts = parseArgs(process.argv.slice(2))
const outDir = resolve(opts.outDir)
mkdirSync(outDir, { recursive: true })
const envMeta = {
  timestamp_utc: new Date().toISOString(),
  node: process.version,
  platform: process.platform,
  arch: process.arch,
  configs: opts.configs,
  options: opts,
}
writeFileSync(join(outDir, 'env.json'), JSON.stringify(envMeta, null, 2) + '\n')

const records = []
for (const name of opts.configs) {
  if (!(name in CONFIGS)) throw new Error(`Unknown config: ${name}`)
  const extra = CONFIGS[name]
  const jsonPath = join(outDir, `${name}.json`)
  const tsvPath = join(outDir, `${name}.tsv`)
  const args = [
    'tools/perf_compare/run.mjs',
    '--no-baseline',
    '--suite', opts.suite,
    '--target', opts.target,
    '--sets', String(opts.sets),
    '--warmup', String(opts.warmup),
    '--iters', String(opts.iters),
    '--label', name,
    '--out', jsonPath,
    '--tsv', tsvPath,
  ]
  if (extra) args.push('--extra', `--ssa-simplify=${extra}`)
  console.log(`[phase19] config=${name} extra=${extra || '(default all)'}`)
  const r = spawnSync(process.execPath, args, { stdio: 'inherit' })
  if (r.status !== 0) throw new Error(`perf_compare failed for config ${name} (exit ${r.status})`)
  if (!existsSync(jsonPath)) throw new Error(`missing report ${jsonPath}`)
  const report = JSON.parse(readFileSync(jsonPath, 'utf8'))
  for (const rec of report.records) records.push({ config: name, ...rec })
}

const refByKey = new Map()
for (const r of records) {
  if (r.config !== 'ref') continue
  refByKey.set(`${r.target}:${r.workload}:${r.label === 'current' ? 'candidate' : r.label}`, r)
}
for (const r of records) {
  const isOriginal = r.label === 'original' || r.label === 'original_wasm'
  const key = `${r.target}:${r.workload}:${isOriginal ? 'original' : 'candidate'}`
  const ref = refByKey.get(key)
  r.ratio_vs_ref = ref && !isOriginal ? r.run_ms_median / ref.run_ms_median : null
}
const lines = ['config\ttarget\tworkload\tkind\tmbt_bytes\tbytes\tgzip_bytes\ttranspile_ms\tbuild_ms\trun_ms_median\trun_ms_iqr\tsamples\tratio_vs_original\tratio_vs_ref']
for (const r of records) {
  const kind = r.label === 'original' || r.label === 'original_wasm' ? 'original' : 'candidate'
  lines.push([
    r.config, r.target, r.workload, kind,
    r.mbt_bytes ?? '', r.bytes ?? '', r.gzip_bytes ?? '', r.transpile_ms ?? '', r.build_ms ?? '',
    r.run_ms_median ?? '', r.run_ms_iqr ?? '', r.samples ?? '', r.ratio_vs_original ?? '', r.ratio_vs_ref ?? '',
  ].join('\t'))
}
writeFileSync(join(outDir, 'summary.tsv'), lines.join('\n') + '\n')
writeFileSync(join(outDir, 'summary.json'), JSON.stringify({ env: envMeta, records }, null, 2) + '\n')
console.log(`[phase19] wrote ${join(outDir, 'summary.tsv')}`)
