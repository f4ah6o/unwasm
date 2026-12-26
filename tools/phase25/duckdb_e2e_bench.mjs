#!/usr/bin/env node
/**
 * Phase 25/26 DuckDB-Wasm End-to-End Benchmark & CPU Profiling Orchestrator.
 *
 * Executes D0-D8 with benchmark integrity guarantees:
 *   - Exclusive benchmark lock (tools/phase20/manifest.mjs)
 *   - D0: fixture verified (Wasm magic/version/section framing + SHA-256 + byte size)
 *   - D1: transpilation completed (or REUSED_VERIFIED via Phase 26 artifact validation)
 *   - D2: MoonBit JS split build completed (or REUSED_VERIFIED with strict D1->D2 manifest chain)
 *   - Reused stages report fresh_duration_ms=null and historical_duration_ms from manifest (never 0)
 *   - D3-D8: >= 5 independent runs each of Original DuckDB Wasm oracle and BASE generated JS
 *   - Exact oracle comparison (NULL, BIGINT, DECIMAL, float tol, ordering, column types, row counts)
 *   - Separated init vs DDL vs SQL execution vs verification timings, RSS, and JS heap stats
 *   - Node.js --cpu-prof capture of generated JS running DuckDB SQL + top-30 hotspot classification
 *
 * Node 18+ compatible (avoids import.meta.dirname).
 */
import { spawnSync } from 'node:child_process'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { fetchFixture, FIXTURES, verifyFixture } from '../phase20/fixtures.mjs'
import { ratio, summarize } from '../phase20/lib.mjs'
import {
  DEFAULT_RUNTIME_DEP_PATHS,
  STAGE_STATUS,
  acquireBenchLock,
  buildExpectedStageIdentity,
  collectCompilerIdentity,
  collectRuntimeDependencyHashes,
  collectSourceIdentity,
  makeStageResult,
  recordCompletedStageManifest,
  verifyStageArtifactReuse,
  verifyWasmFixtureFile,
} from '../phase26/artifact_validation.mjs'
import { validateOraclePayload, verifyRunAgainstOracle } from './duckdb_sql_worker.mjs'
import { analyzeCpuProfile } from './profile_classify.mjs'

const __dirname = dirname(fileURLToPath(import.meta.url))
const root = resolve(__dirname, '../..')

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
  const totalVerify = compactStats(runs.map((r) => r.timings.total_verify_ms ?? null))
  const teardown = compactStats(runs.map((r) => r.timings.teardown_ms))
  const maxRssMb = compactStats(runs.map((r) => r.memory.max_rss_kb / 1024))
  const heapUsedMb = compactStats(runs.map((r) => r.memory.heap_used_bytes / (1024 * 1024)))
  const heapTotalMb = compactStats(runs.map((r) => r.memory.heap_total_bytes / (1024 * 1024)))

  const queryIds = runs[0]?.queries?.map((q) => q.id) ?? []
  const queries = {}
  for (const id of queryIds) {
    const qRuns = runs.map((r) => r.queries.find((q) => q.id === id))
    queries[id] = {
      pass_all: qRuns.length > 0 && qRuns.every((q) => q?.status === 'pass'),
      row_count: qRuns[0]?.table?.row_count ?? null,
      total_ms: compactStats(qRuns.map((q) => q.total_ms[0])),
      exec_ms: compactStats(qRuns.map((q) => q.exec_ms[0])),
      fetch_ms: compactStats(qRuns.map((q) => q.fetch_ms[0])),
      verify_ms: compactStats(qRuns.map((q) => q.verify_ms ?? null)),
    }
  }

  return {
    runs: runs.length,
    all_passed: runs.length > 0 && runs.every((r) => r.status === 'PASS'),
    duckdb_version: runs[0]?.duckdb_version ?? null,
    init_total_ms: initTotal,
    engine_load_ms: engineLoad,
    runtime_init_ms: runtimeInit,
    connect_ms: connect,
    ddl_load_ms: ddlLoad,
    total_sql_ms: totalSql,
    total_verify_ms: totalVerify,
    teardown_ms: teardown,
    max_rss_mb: maxRssMb,
    heap_used_mb: heapUsedMb,
    heap_total_mb: heapTotalMb,
    queries,
  }
}

function defaultBuildConfig() {
  return {
    ssa_simplify: 'default',
    demand_i64: false,
    build_flags: [],
    split_flags: [],
    minify: false,
    bundle: false,
    lazy: false,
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

  const lock = acquireBenchLock(workDir)
  try {
    const milestones = {
      D0: makeStageResult({ id: 'D0', name: 'fixture_verified', status: STAGE_STATUS.NOT_RUN, reason: 'not_executed' }),
      D1: makeStageResult({ id: 'D1', name: 'transpilation_completed', stage: 'transpile', status: STAGE_STATUS.NOT_RUN, reason: 'not_executed' }),
      D2: makeStageResult({ id: 'D2', name: 'moonbit_js_build_completed', stage: 'split-esm', status: STAGE_STATUS.NOT_RUN, reason: 'not_executed' }),
      D3: makeStageResult({ id: 'D3', name: 'generated_js_loaded', status: STAGE_STATUS.NOT_RUN, reason: 'not_executed' }),
      D4: makeStageResult({ id: 'D4', name: 'runtime_initialized', status: STAGE_STATUS.NOT_RUN, reason: 'not_executed' }),
      D5: makeStageResult({ id: 'D5', name: 'connection_opened', status: STAGE_STATUS.NOT_RUN, reason: 'not_executed' }),
      D6: makeStageResult({ id: 'D6', name: 'ddl_and_load_completed', status: STAGE_STATUS.NOT_RUN, reason: 'not_executed' }),
      D7: makeStageResult({ id: 'D7', name: 'sql_queries_verified', status: STAGE_STATUS.NOT_RUN, reason: 'not_executed' }),
      D8: makeStageResult({ id: 'D8', name: 'teardown_completed', status: STAGE_STATUS.NOT_RUN, reason: 'not_executed' }),
    }

    // D0: fixture verified (binary framing + pinned SHA-256 + byte size)
    const tD0 = performance.now()
    const pinnedFixture = FIXTURES['duckdb-base']
    let fixture = verifyFixture(cacheDir, 'duckdb-base')
    if (!fixture.ok) fixture = fetchFixture(cacheDir, 'duckdb-base')
    const d0Check = verifyWasmFixtureFile(fixture.path, {
      expectedSha256: pinnedFixture.sha256,
      expectedBytes: pinnedFixture.bytes,
    })
    milestones.D0 = makeStageResult({
      id: 'D0',
      name: 'fixture_verified',
      status: d0Check.milestone.status,
      freshDurationMs: performance.now() - tD0,
      reason: d0Check.milestone.reason,
    })
    if (!milestones.D0.reached) {
      throw new Error(`D0 failed: ${milestones.D0.reason}`)
    }

    const cli = join(root, '_build/native/release/build/cmd/main/main.exe')
    const splitter = join(root, '_build/native/release/build/tools/build_split_js/build_split_js.exe')
    const sourceIdentity = collectSourceIdentity(root, { excludePaths: [opts.workDir] })
    const runtimeDeps = collectRuntimeDependencyHashes(root, DEFAULT_RUNTIME_DEP_PATHS)
    if (!runtimeDeps.ok) {
      throw new Error(`Missing required runtime dependencies: ${runtimeDeps.missing.join(', ')}`)
    }
    const fixtureInput = {
      fixture_name: 'duckdb-base',
      fixture_version: pinnedFixture.version,
      wasm_sha256: d0Check.fixture.sha256,
      wasm_bytes: d0Check.fixture.bytes,
    }
    const config = defaultBuildConfig()

    // D1: transpilation (verified manifest reuse only — NEVER existsSync(moon.mod.json))
    const d1Compiler = collectCompilerIdentity({ binaryPath: cli, target: 'js', buildProfile: 'release' })
    const d1Identity = buildExpectedStageIdentity({
      source: sourceIdentity,
      input: fixtureInput,
      compiler: d1Compiler,
      config,
      runtimeDeps: runtimeDeps.hashes,
      upstreamManifestSha256: null,
    })

    let d1ManifestSha256 = null
    if (opts.reuseGenerated) {
      const reuse = verifyStageArtifactReuse({
        workDir,
        stage: 'transpile',
        stageDir: generatedDir,
        expectedIdentity: d1Identity,
        requireRuntimeDeps: true,
        milestoneId: 'D1',
        milestoneName: 'transpilation_completed',
      })
      if (reuse.ok) {
        milestones.D1 = reuse.milestone
        d1ManifestSha256 = reuse.manifest_sha256
      } else {
        console.log(`[phase25-e2e] D1 reuse rejected (${reuse.milestone.reason}); regenerating`)
      }
    }
    if (!d1ManifestSha256) {
      const res = must(runCmd(cli, [fixture.path, generatedDir, 'audit/duckdb']), 'D1 transpile')
      const written = recordCompletedStageManifest({
        workDir,
        stage: 'transpile',
        stageDir: generatedDir,
        identity: d1Identity,
        durationMs: res.ms,
      })
      d1ManifestSha256 = written.sha256
      milestones.D1 = makeStageResult({
        id: 'D1',
        name: 'transpilation_completed',
        stage: 'transpile',
        status: STAGE_STATUS.PASS,
        reused: false,
        freshDurationMs: res.ms,
        manifestSha256: d1ManifestSha256,
      })
    }

    // D2: MoonBit JS split build (verified manifest chain D1->D2 — NEVER existsSync(index.mjs))
    const d2Compiler = collectCompilerIdentity({ binaryPath: splitter, target: 'js', buildProfile: 'release' })
    const d2Identity = buildExpectedStageIdentity({
      source: sourceIdentity,
      input: fixtureInput,
      compiler: d2Compiler,
      config,
      runtimeDeps: runtimeDeps.hashes,
      upstreamManifestSha256: d1ManifestSha256,
    })

    let d2ManifestSha256 = null
    if (opts.reuseSplit) {
      const reuse = verifyStageArtifactReuse({
        workDir,
        stage: 'split-esm',
        stageDir: splitDir,
        expectedIdentity: d2Identity,
        requireRuntimeDeps: true,
        checkSplitJs: true,
        milestoneId: 'D2',
        milestoneName: 'moonbit_js_build_completed',
      })
      if (reuse.ok) {
        milestones.D2 = reuse.milestone
        d2ManifestSha256 = reuse.manifest_sha256
      } else {
        console.log(`[phase25-e2e] D2 reuse rejected (${reuse.milestone.reason}); rebuilding`)
      }
    }
    if (!d2ManifestSha256) {
      const res = must(runCmd(splitter, [generatedDir, splitDir]), 'D2 build_split_js')
      const written = recordCompletedStageManifest({
        workDir,
        stage: 'split-esm',
        stageDir: splitDir,
        identity: d2Identity,
        durationMs: res.ms,
      })
      d2ManifestSha256 = written.sha256
      milestones.D2 = makeStageResult({
        id: 'D2',
        name: 'moonbit_js_build_completed',
        stage: 'split-esm',
        status: STAGE_STATUS.PASS,
        reused: false,
        freshDurationMs: res.ms,
        manifestSha256: d2ManifestSha256,
      })
    }

    const workerScript = join(__dirname, 'duckdb_sql_worker.mjs')
    const nodeArgsBase = [`--max-old-space-size=${opts.maxOldSpaceMb}`, workerScript]

    // Independent runs: Original DuckDB Wasm oracle (verify cross-run agreement)
    const wasmRuns = []
    let oracleJsonPath = null
    let baselineOracleData = null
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
      const parsed = JSON.parse(readFileSync(outPath, 'utf8'))
      const oracleCheck = validateOraclePayload(parsed)
      if (!oracleCheck.ok) {
        throw new Error(`wasm oracle run ${i + 1} produced invalid oracle: ${oracleCheck.reasons.join('; ')}`)
      }
      if (!oracleJsonPath) {
        oracleJsonPath = outPath
        baselineOracleData = parsed
      } else {
        const crossCheck = verifyRunAgainstOracle(parsed.queries, baselineOracleData)
        if (!crossCheck.ok) {
          throw new Error(`wasm oracle run ${i + 1} disagreed with run 1: ${crossCheck.reasons.join('; ')}`)
        }
      }
      wasmRuns.push(parsed)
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
      const allReached = genRuns.length > 0 && genRuns.every((r) => r.milestones?.[id]?.reached)
      const med = summarize(genRuns.map((r) => r.milestones?.[id]?.duration_ms)).median
      milestones[id] = makeStageResult({
        id,
        name: milestones[id].name,
        status: allReached ? STAGE_STATUS.PASS : STAGE_STATUS.FAIL,
        freshDurationMs: med,
        reason: allReached ? null : 'one_or_more_runs_failed',
      })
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
      schema: 'unwasm-phase26-duckdb-e2e-v1',
      timestamp_utc: new Date().toISOString(),
      node: process.version,
      fixture: {
        name: 'duckdb-base',
        path: fixture.path,
        bytes: d0Check.fixture.bytes,
        sha256: d0Check.fixture.sha256,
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
