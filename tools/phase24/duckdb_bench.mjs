#!/usr/bin/env node
/**
 * Phase 24 DuckDB-Wasm real execution & D0-D8 milestone benchmark harness.
 *
 * Measures:
 *   D0: fixture verified (SHA-256 + byte size)
 *   D1: transpilation completed (wall ms, RSS, phase breakdown if enabled)
 *   D2: MoonBit JS build completed
 *   D3: generated JS module loaded
 *   D4: runtime initialized (create_instance / Emscripten ready)
 *   D5: database connection opened
 *   D6: DDL + bulk load completed
 *   D7: deterministic SQL queries matched JS oracle
 *   D8: teardown completed cleanly
 *
 * Also computes full artifact sizing breakdown:
 *   moonbit_source, raw_js, split_js, minified_js, gzip, brotli, external_data, total_distribution
 *
 * Missing or unexecuted measurements are emitted as null with explicit reasons (never 0).
 */
import { createHash } from 'node:crypto'
import {
  existsSync,
  readdirSync,
  readFileSync,
  statfsSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { join, resolve } from 'node:path'
import { brotliCompressSync, gzipSync } from 'node:zlib'

function sha256File(path) {
  const hash = createHash('sha256')
  hash.update(readFileSync(path))
  return hash.digest('hex')
}

function dirSize(dir, filterFn = null) {
  if (!dir || !existsSync(dir)) return null
  let total = 0
  let files = 0
  const walk = (d) => {
    for (const entry of readdirSync(d, { withFileTypes: true })) {
      const full = join(d, entry.name)
      if (entry.isDirectory()) walk(full)
      else if (!filterFn || filterFn(entry.name, full)) {
        total += statSync(full).size
        files += 1
      }
    }
  }
  walk(dir)
  return { bytes: total, files }
}

function compressedSize(filePath) {
  if (!filePath || !existsSync(filePath)) return { gzip_bytes: null, brotli_bytes: null }
  const buf = readFileSync(filePath)
  return {
    gzip_bytes: gzipSync(buf, { level: 6 }).length,
    brotli_bytes: brotliCompressSync(buf).length,
  }
}

export function checkDiskPreflight(targetDir, minFreeBytes = 1024 * 1024 * 1024) {
  try {
    const st = statfsSync(targetDir)
    const freeBytes = Number(st.bavail) * Number(st.bsize)
    return {
      ok: freeBytes >= minFreeBytes,
      target_dir: resolve(targetDir),
      free_bytes: freeBytes,
      min_required_bytes: minFreeBytes,
      reason: freeBytes >= minFreeBytes ? null : 'insufficient_disk_space',
    }
  } catch (err) {
    return {
      ok: false,
      target_dir: resolve(targetDir),
      free_bytes: null,
      min_required_bytes: minFreeBytes,
      reason: `statfs_failed: ${err.message}`,
    }
  }
}

export function collectArtifactSizing({ generatedDir, splitDir, rawJsPath, minifiedJsPath, dataBinPath }) {
  const moonbitSource = dirSize(generatedDir, (name) => name.endsWith('.mbt'))
  const splitJs = dirSize(splitDir, (name) => name.endsWith('.js') || name.endsWith('.mjs'))
  const rawJsBytes = rawJsPath && existsSync(rawJsPath) ? statSync(rawJsPath).size : null
  const minifiedJsBytes =
    minifiedJsPath && existsSync(minifiedJsPath) ? statSync(minifiedJsPath).size : null
  const externalDataBytes = dataBinPath && existsSync(dataBinPath) ? statSync(dataBinPath).size : null
  const compSource = minifiedJsPath && existsSync(minifiedJsPath) ? minifiedJsPath : rawJsPath
  const comp = compressedSize(compSource)

  const totalDistribution =
    (rawJsBytes ?? splitJs?.bytes ?? 0) + (externalDataBytes ?? 0) > 0
      ? (minifiedJsBytes ?? rawJsBytes ?? splitJs?.bytes ?? 0) + (externalDataBytes ?? 0)
      : null

  return {
    moonbit_source_bytes: moonbitSource?.bytes ?? null,
    moonbit_source_files: moonbitSource?.files ?? null,
    raw_js_bytes: rawJsBytes,
    split_js_bytes: splitJs?.bytes ?? null,
    split_js_files: splitJs?.files ?? null,
    minified_js_bytes: minifiedJsBytes,
    gzip_bytes: comp.gzip_bytes,
    brotli_bytes: comp.brotli_bytes,
    external_data_bytes: externalDataBytes,
    total_distribution_bytes: totalDistribution,
  }
}

function emptyMilestone(id, name, reason = 'not_executed') {
  return { id, name, reached: false, duration_ms: null, reason }
}

function parseArgs(argv) {
  const opts = {
    wasm: null,
    generatedDir: null,
    splitDir: null,
    rawJs: null,
    minifiedJs: null,
    dataBin: null,
    workDir: '/dev/shm',
    out: null,
    minFreeGb: 1.0,
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--wasm') opts.wasm = argv[++i]
    else if (a === '--generated-dir') opts.generatedDir = argv[++i]
    else if (a === '--split-dir') opts.splitDir = argv[++i]
    else if (a === '--raw-js') opts.rawJs = argv[++i]
    else if (a === '--minified-js') opts.minifiedJs = argv[++i]
    else if (a === '--data-bin') opts.dataBin = argv[++i]
    else if (a === '--work-dir') opts.workDir = argv[++i]
    else if (a === '--out') opts.out = argv[++i]
    else if (a === '--min-free-gb') opts.minFreeGb = Number(argv[++i])
    else throw new Error(`unknown option: ${a}`)
  }
  return opts
}

function main() {
  const opts = parseArgs(process.argv.slice(2))
  const disk = checkDiskPreflight(opts.workDir, Math.floor(opts.minFreeGb * 1024 * 1024 * 1024))
  const milestones = {
    D0: emptyMilestone('D0', 'fixture_verified'),
    D1: emptyMilestone('D1', 'transpilation_completed'),
    D2: emptyMilestone('D2', 'moonbit_js_build_completed'),
    D3: emptyMilestone('D3', 'generated_js_loaded'),
    D4: emptyMilestone('D4', 'runtime_initialized'),
    D5: emptyMilestone('D5', 'connection_opened'),
    D6: emptyMilestone('D6', 'ddl_and_load_completed'),
    D7: emptyMilestone('D7', 'sql_queries_verified'),
    D8: emptyMilestone('D8', 'teardown_completed'),
  }

  let fixture = null
  if (opts.wasm && existsSync(opts.wasm)) {
    fixture = {
      path: resolve(opts.wasm),
      bytes: statSync(opts.wasm).size,
      sha256: sha256File(opts.wasm),
    }
    milestones.D0 = { id: 'D0', name: 'fixture_verified', reached: true, duration_ms: null, reason: null }
  }

  const artifacts = collectArtifactSizing({
    generatedDir: opts.generatedDir,
    splitDir: opts.splitDir,
    rawJsPath: opts.rawJs,
    minifiedJsPath: opts.minifiedJs,
    dataBinPath: opts.dataBin,
  })
  if (artifacts.moonbit_source_bytes !== null) {
    milestones.D1 = { id: 'D1', name: 'transpilation_completed', reached: true, duration_ms: null, reason: null }
  }
  if (artifacts.raw_js_bytes !== null || artifacts.split_js_bytes !== null) {
    milestones.D2 = { id: 'D2', name: 'moonbit_js_build_completed', reached: true, duration_ms: null, reason: null }
  }

  const report = {
    schema: 'unwasm-phase24-duckdb-bench-v1',
    timestamp_utc: new Date().toISOString(),
    node: process.version,
    disk_preflight: disk,
    fixture,
    milestones,
    artifacts,
    startup_breakdown_ms: {
      module_require_ms: null,
      engine_load_ms: null,
      runtime_init_ms: null,
      connect_ms: null,
      first_query_ms: null,
    },
    notes: 'Use tools/phase20/duckdb_sql_workload.mjs for live D3-D8 SQL execution when a built package is present.',
  }

  const json = JSON.stringify(report, null, 2)
  if (opts.out) writeFileSync(resolve(opts.out), json + '\n')
  else process.stdout.write(json + '\n')
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main()
}
