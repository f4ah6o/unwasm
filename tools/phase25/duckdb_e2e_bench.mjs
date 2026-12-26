#!/usr/bin/env node
/**
 * Phase 25 DuckDB-Wasm End-to-End Benchmark & CPU Profiling Orchestrator (PR 25-A).
 *
 * Executes D0-D8 with benchmark hygiene:
 *   - Exclusive benchmark lock (tools/phase20/manifest.mjs)
 *   - D0: fixture verified (SHA-256 + byte size)
 *   - D1: transpilation completed (or verified reuse)
 *   - D2: MoonBit JS split build completed (or verified reuse)
 *   - D3-D8: >= 5 independent runs each of Original DuckDB Wasm oracle and BASE generated JS
 *   - Exact oracle comparison (NULL, BIGINT, DECIMAL, float tol, ordering, column types, row counts)
 *   - Separated init vs DDL vs SQL execution timings, RSS, and JS heap stats (median/p95/min/max)
 *   - Node.js --cpu-prof capture of generated JS running DuckDB SQL + top-30 hotspot classification
 */
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'
import { pathToFileURL } from 'node:url'
import { fetchFixture, verifyFixture } from '../phase20/fixtures.mjs'
import { ratio, summarize } from '../phase20/lib.mjs'
import { acquireBenchLock } from '../phase20/manifest.mjs'
import { analyzeCpuProfile } from './profile_classify.mjs'

const root = resolve(import.meta.dirname, '../..')

function parseArgs(argv) {
  const opts = {
    workDir: '.local/phase25/duckdb-base',
    cacheDir: '.local/phase25/fixtures',
    pkgDir: '.local/phase25/duckdb-pkg',
    runs: 5,
    reuseGenerated: false,
    reuseSplit: false,
    skipProfile: false,
    out: null,
    maxOldSpaceMb: 4096,
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--work-dir') opts.workDir = argv[++i]
    else if (a === '--cache') opts.cacheDir = argv[++i]
    else if (a === '--pkg-dir') opts.pkgDir = argv[++i]
    else if (a === '--runs') opts.runs = Number(argv[++i])
    else if (a === '--reuse-generated') opts.reuseGenerated = true
    else if (a === '--reuse-split') opts.reuseSplit = true
    else if (a === '--skip-profile') opts.skipProfile = true
    else if (a === '--out') opts.out = argv[++i]
    else if (a === '--max-old-space-mb') opts.maxOldSpaceMb = Number(argv[++i])
    else throw new Error(`unknown option: ${a}`)
  }
  return opts
}

function runCmd(cmd, args, cwd = root) {
  const t0 = performance.now()
  const res = spawnSync(cmd, args, {
    cwd,
    encoding: 'utf8',
    maxBuffer: 1024 * 1024 * 1024,
  })
  return {
    status: res.status ?? 1,
    stdout: res.stdout ?? '',
    stderr: res.stderr ?? '',
    ms: performance.now() - t0,
  }
}

function must(res, label) {
  if (res.status !== 0) {
    throw new Error(`${label} failed (exit ${res.status}):\n${res.stdout.slice(-2000)}\n${res.stderr.slice(-2000)}`)
  }
  return res
}

function compactStats(samples) {
  const s = summarize(samples)
  return { n: s.n, min: s.min, median: s.median, p95: s.p95, max: s.max, mean: s.mean }
}

function aggregateWorkerRuns(runs) {
  const initTotal = compactStats(runs.map((r) => r.timings.init_total_ms))
  const engineLoad = compactStats(runs.map((r) => r.timings.engine_load_ms))
  const runtimeInit = compactStats(runs.map((r) => r.timings.runtime_init_ms))
  const connect = compactStats(runs.map((r) => r.timings.connect_ms))
  const ddlLoad = compactStats(runs.map((r) => r.timings.ddl_load_ms))
  const totalSql = compactStats(runs.map((r) => r.timings.total_sql_ms))
  const teardown = compactStats(runs.map((r) => r.timings.teardown_ms))
  const maxRssMb = compactStats(runs.map((r) => r.memory.max_rss_kb / 1024))
  const heapUsedMb = compactStats(runs.map((r) => r.memory.heap_used_bytes / (1024 * 1024)))
  const heapTotalMb = compactStats(runs.map((r) => r.memory.heap_total_bytes / (1024 * 1024)))

  const queryIds = runs[0]?.queries?.map((q) => q.id) ?? []
  const queries = {}
  for (const id of queryIds) {
    const qRuns = runs.map((r) => r.queries.find((q) => q.id === id))
    queries[id] = {
      pass_all: qRuns.every((q) => q?.status === 'pass'),
      row_count: qRuns[0]?.table?.row_count ?? null,
      total_ms: compactStats(qRuns.map((q) => q.total_ms[0])),
      exec_ms: compactStats(qRuns.map((q) => q.exec_ms[0])),
      fetch_ms: compactStats(qRuns.map((q) => q.fetch_ms[0])),
    }
  }

  return {
    runs: runs.length,
    all_passed: runs.every((r) => r.status === 'PASS'),
    duckdb_version: runs[0]?.duckdb_version ?? null,
    init_total_ms: initTotal,
    engine_load_ms: engineLoad,
    runtime_init_ms: runtimeInit,
    connect_ms: connect,
    ddl_load_ms: ddlLoad,
    total_sql_ms: totalSql,
    teardown_ms: teardown,
    max_rss_mb: maxRssMb,
    heap_used_mb: heapUsedMb,
    heap_total_mb: heapTotalMb,
    queries,
  }
}

function main() {
  const opts = parseArgs(process.argv.slice(2))
  const workDir = resolve(root, opts.workDir)
  const cacheDir = resolve(root, opts.cacheDir)
  const pkgDir = resolve(root, opts.pkgDir)
  const generatedDir = join(workDir, 'generated')
  const splitDir = join(workDir, 'split')
  const runsDir = join(workDir, 'runs')
  const profileDir = join(workDir, 'profiles')
  mkdirSync(runsDir, { recursive: true })
  mkdirSync(profileDir, { recursive: true })

  const lock = acquireBenchLock(join(workDir, '.bench.lock'))
  try {
    const milestones = {
      D0: { reached: false, duration_ms: null, reason: 'not_executed' },
      D1: { reached: false, duration_ms: null, reason: 'not_executed' },
      D2: { reached: false, duration_ms: null, reason: 'not_executed' },
      D3: { reached: false, duration_ms: null, reason: 'not_executed' },
      D4: { reached: false, duration_ms: null, reason: 'not_executed' },
      D5: { reached: false, duration_ms: null, reason: 'not_executed' },
      D6: { reached: false, duration_ms: null, reason: 'not_executed' },
      D7: { reached: false, duration_ms: null, reason: 'not_executed' },
      D8: { reached: false, duration_ms: null, reason: 'not_executed' },
    }

    // D0: fixture verified
    const tD0 = performance.now()
    let fixture = verifyFixture(cacheDir, 'duckdb-base')
    if (!fixture.ok) fixture = fetchFixture(cacheDir, 'duckdb-base')
    milestones.D0 = { reached: fixture.ok, duration_ms: performance.now() - tD0, reason: fixture.ok ? null : 'fixture_verification_failed' }
    if (!fixture.ok) throw new Error('D0 failed: duckdb-base fixture verification failed')

    // D1: transpilation
    const tD1 = performance.now()
    if (opts.reuseGenerated && existsSync(join(generatedDir, 'moon.mod.json'))) {
      milestones.D1 = { reached: true, duration_ms: 0, reason: 'reused_existing_generated_dir' }
    } else {
      const cli = join(root, '_build/native/release/build/cmd/main/main.exe')
      must(runCmd(cli, [fixture.path, generatedDir, 'audit/duckdb']), 'D1 transpile')
      milestones.D1 = { reached: true, duration_ms: performance.now() - tD1, reason: null }
    }

    // D2: MoonBit JS split build
    const tD2 = performance.now()
    if (opts.reuseSplit && existsSync(join(splitDir, 'index.mjs'))) {
      milestones.D2 = { reached: true, duration_ms: 0, reason: 'reused_existing_split_dir' }
    } else {
      const splitter = join(root, '_build/native/release/build/tools/build_split_js/build_split_js.exe')
      must(runCmd(splitter, [generatedDir, splitDir]), 'D2 build_split_js')
      milestones.D2 = { reached: true, duration_ms: performance.now() - tD2, reason: null }
    }

    const workerScript = join(import.meta.dirname, 'duckdb_sql_worker.mjs')
    const nodeArgsBase = [`--max-old-space-size=${opts.maxOldSpaceMb}`, workerScript]

    // Independent runs: Original DuckDB Wasm oracle
    const wasmRuns = []
    let oracleJsonPath = null
    for (let i = 0; i < opts.runs; i++) {
      const outPath = join(runsDir, `wasm_run_${i + 1}.json`)
      const res = must(
        runCmd(process.execPath, [
          ...nodeArgsBase,
          '--mode', 'wasm',
          '--wasm', fixture.path,
          '--pkg-dir', pkgDir,
          '--out', outPath,
        ]),
        `wasm oracle run ${i + 1}`,
      )
      process.stdout.write(res.stdout)
      if (!oracleJsonPath) oracleJsonPath = outPath
      wasmRuns.push(JSON.parse(readFileSync(outPath, 'utf8')))
    }

    // Independent runs: BASE generated JS (verified against Original DuckDB Wasm oracle)
    const genRuns = []
    for (let i = 0; i < opts.runs; i++) {
      const outPath = join(runsDir, `generated_run_${i + 1}.json`)
      const res = must(
        runCmd(process.execPath, [
          ...nodeArgsBase,
          '--mode', 'generated',
          '--wasm', fixture.path,
          '--generated', generatedDir,
          '--split', splitDir,
          '--pkg-dir', pkgDir,
          '--oracle-json', oracleJsonPath,
          '--out', outPath,
        ]),
        `generated JS run ${i + 1}`,
      )
      process.stdout.write(res.stdout)
      genRuns.push(JSON.parse(readFileSync(outPath, 'utf8')))
    }

    // Roll up D3-D8 from generated JS runs
    for (const id of ['D3', 'D4', 'D5', 'D6', 'D7', 'D8']) {
      const allReached = genRuns.every((r) => r.milestones?.[id]?.reached)
      const med = summarize(genRuns.map((r) => r.milestones?.[id]?.duration_ms)).median
      milestones[id] = {
        reached: allReached,
        duration_ms: med,
        reason: allReached ? null : 'one_or_more_runs_failed',
      }
    }

    // CPU profile of generated JS running DuckDB SQL
    let cpuProfileSummary = null
    if (!opts.skipProfile) {
      const profOutJson = join(profileDir, 'generated_profile_run.json')
      const profName = `duckdb_generated_${Date.now()}.cpuprofile`
      const profRes = must(
        runCmd(process.execPath, [
          `--max-old-space-size=${opts.maxOldSpaceMb}`,
          '--cpu-prof',
          `--cpu-prof-dir=${profileDir}`,
          `--cpu-prof-name=${profName}`,
          workerScript,
          '--mode', 'generated',
          '--wasm', fixture.path,
          '--generated', generatedDir,
          '--split', splitDir,
          '--pkg-dir', pkgDir,
          '--oracle-json', oracleJsonPath,
          '--iters', '3',
          '--out', profOutJson,
        ]),
        'generated JS CPU profile run',
      )
      process.stdout.write(profRes.stdout)
      const profFile = join(profileDir, profName)
      const rawProf = JSON.parse(readFileSync(profFile, 'utf8'))
      cpuProfileSummary = analyzeCpuProfile(rawProf, { limit: 30, generatedDir })
      writeFileSync(join(profileDir, 'cpu_profile_summary.json'), JSON.stringify(cpuProfileSummary, null, 2))
    }

    const wasmAgg = aggregateWorkerRuns(wasmRuns)
    const genAgg = aggregateWorkerRuns(genRuns)
    const comparison = {
      init_total_ratio: ratio(genAgg.init_total_ms.median, wasmAgg.init_total_ms.median),
      ddl_load_ratio: ratio(genAgg.ddl_load_ms.median, wasmAgg.ddl_load_ms.median),
      total_sql_ratio: ratio(genAgg.total_sql_ms.median, wasmAgg.total_sql_ms.median),
      max_rss_ratio: ratio(genAgg.max_rss_mb.median, wasmAgg.max_rss_mb.median),
      heap_used_ratio: ratio(genAgg.heap_used_mb.median, wasmAgg.heap_used_mb.median),
      per_query_ratio: Object.fromEntries(
        Object.keys(wasmAgg.queries).map((id) => [
          id,
          ratio(genAgg.queries[id]?.total_ms?.median, wasmAgg.queries[id]?.total_ms?.median),
        ]),
      ),
    }

    const report = {
      schema: 'unwasm-phase25-duckdb-e2e-v1',
      timestamp_utc: new Date().toISOString(),
      node: process.version,
      fixture: {
        name: 'duckdb-base',
        path: fixture.path,
        bytes: fixture.bytes,
        sha256: fixture.sha256,
      },
      milestones,
      original_wasm: wasmAgg,
      generated_js: genAgg,
      comparison,
      cpu_profile: cpuProfileSummary,
    }

    const outPath = resolve(opts.out ?? join(workDir, 'phase25_duckdb_e2e_report.json'))
    writeFileSync(outPath, JSON.stringify(report, null, 2))
    console.log(`\n[phase25-e2e] Report written to ${outPath}`)
    console.log(
      `[phase25-e2e] Init median: wasm=${wasmAgg.init_total_ms.median.toFixed(1)}ms vs gen=${genAgg.init_total_ms.median.toFixed(1)}ms (${comparison.init_total_ratio?.toFixed(2)}x)`,
    )
    console.log(
      `[phase25-e2e] DDL  median: wasm=${wasmAgg.ddl_load_ms.median.toFixed(1)}ms vs gen=${genAgg.ddl_load_ms.median.toFixed(1)}ms (${comparison.ddl_load_ratio?.toFixed(2)}x)`,
    )
    console.log(
      `[phase25-e2e] SQL  median: wasm=${wasmAgg.total_sql_ms.median.toFixed(1)}ms vs gen=${genAgg.total_sql_ms.median.toFixed(1)}ms (${comparison.total_sql_ratio?.toFixed(2)}x)`,
    )
  } finally {
    lock.release()
  }
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  main()
}
