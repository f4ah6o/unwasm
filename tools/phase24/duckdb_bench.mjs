#!/usr/bin/env node
/**
 * Phase 24 DuckDB-Wasm real execution & D0-D8 milestone benchmark harness.
 *
 * Milestones (each has explicit status: PASS | FAIL | NOT_RUN | UNVERIFIED | BLOCKED):
 *   D0: fixture verified (valid WebAssembly magic/version/framing + SHA-256 + byte size)
 *   D1: transpilation completed (verified via Phase 22 stage manifest + output tree hash)
 *   D2: MoonBit JS build completed (verified via moon-build/split-esm manifest chain + JS syntax check)
 *   D3: generated JS module loaded (from real duckdb_sql_workload.mjs execution)
 *   D4: runtime initialized (create_instance / Emscripten ready)
 *   D5: database connection opened
 *   D6: DDL + bulk load completed
 *   D7: deterministic SQL queries matched JS oracle
 *   D8: teardown completed cleanly
 *
 * Missing or unexecuted measurements are emitted as null with explicit reasons (never 0).
 * Milestones are NEVER marked PASS based on file existence or size alone.
 */
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  existsSync,
  readdirSync,
  readFileSync,
  statfsSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { brotliCompressSync, gzipSync } from 'node:zlib'
import {
  MANIFEST_SCHEMA,
  STAGE_CONTRACTS,
  stageManifestPath,
  validateStageReuse,
} from '../phase20/manifest.mjs'

const __dirname = dirname(fileURLToPath(import.meta.url))
const SQL_WORKLOAD_SCRIPT = resolve(__dirname, '../phase20/duckdb_sql_workload.mjs')

export const STATUS = Object.freeze({
  PASS: 'PASS',
  FAIL: 'FAIL',
  NOT_RUN: 'NOT_RUN',
  UNVERIFIED: 'UNVERIFIED',
  BLOCKED: 'BLOCKED',
})

function sha256Buffer(buf) {
  return createHash('sha256').update(buf).digest('hex')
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

function makeMilestone(id, name, status, { durationMs = null, reason = null, details = null } = {}) {
  const m = {
    id,
    name,
    status,
    reached: status === STATUS.PASS,
    duration_ms: durationMs,
    reason,
  }
  if (details !== null) m.details = details
  return m
}

/**
 * Validates WebAssembly binary header (\0asm + version 1) and section framing.
 */
export function validateWasmBinary(buf) {
  if (!Buffer.isBuffer(buf) || buf.length === 0) {
    return { ok: false, reason: 'empty_wasm_file' }
  }
  if (buf.length < 8) {
    return { ok: false, reason: `wasm_too_short: ${buf.length} bytes` }
  }
  if (buf[0] !== 0x00 || buf[1] !== 0x61 || buf[2] !== 0x73 || buf[3] !== 0x6d) {
    return { ok: false, reason: 'invalid_wasm_magic' }
  }
  if (buf[4] !== 0x01 || buf[5] !== 0x00 || buf[6] !== 0x00 || buf[7] !== 0x00) {
    return { ok: false, reason: 'unsupported_wasm_version' }
  }
  let offset = 8
  let sections = 0
  while (offset < buf.length) {
    const sectionId = buf[offset++]
    if (sectionId > 13) {
      return { ok: false, reason: `invalid_wasm_section_id: ${sectionId} at offset ${offset - 1}` }
    }
    let size = 0
    let shift = 0
    let done = false
    while (offset < buf.length) {
      const byte = buf[offset++]
      size |= (byte & 0x7f) << shift
      if ((byte & 0x80) === 0) {
        done = true
        break
      }
      shift += 7
      if (shift > 35) {
        return { ok: false, reason: 'invalid_wasm_leb128_overflow' }
      }
    }
    if (!done) {
      return { ok: false, reason: 'truncated_wasm_section_length' }
    }
    if (size < 0 || offset + size > buf.length) {
      return { ok: false, reason: `truncated_wasm_section: expected ${size} bytes at offset ${offset}` }
    }
    offset += size
    sections += 1
  }
  return { ok: true, sections }
}

export function verifyWasmFixture(wasmPath, { expectedSha256 = null } = {}) {
  if (!wasmPath) {
    return {
      milestone: makeMilestone('D0', 'fixture_verified', STATUS.NOT_RUN, {
        reason: 'wasm_path_not_provided',
      }),
      fixture: null,
    }
  }
  const absPath = resolve(wasmPath)
  if (!existsSync(absPath)) {
    return {
      milestone: makeMilestone('D0', 'fixture_verified', STATUS.FAIL, {
        reason: `missing_wasm_file: ${absPath}`,
      }),
      fixture: null,
    }
  }
  const st = statSync(absPath)
  if (!st.isFile()) {
    return {
      milestone: makeMilestone('D0', 'fixture_verified', STATUS.FAIL, {
        reason: `wasm_path_not_a_file: ${absPath}`,
      }),
      fixture: null,
    }
  }
  const buf = readFileSync(absPath)
  const sha256 = sha256Buffer(buf)
  const wasmCheck = validateWasmBinary(buf)
  const fixture = {
    path: absPath,
    bytes: buf.length,
    sha256,
    valid_wasm: wasmCheck.ok,
    sections: wasmCheck.ok ? wasmCheck.sections : null,
  }
  if (!wasmCheck.ok) {
    return {
      milestone: makeMilestone('D0', 'fixture_verified', STATUS.FAIL, {
        reason: wasmCheck.reason,
      }),
      fixture,
    }
  }
  if (expectedSha256 && sha256 !== expectedSha256) {
    return {
      milestone: makeMilestone('D0', 'fixture_verified', STATUS.FAIL, {
        reason: `wasm_sha256_mismatch: actual=${sha256} expected=${expectedSha256}`,
      }),
      fixture,
    }
  }
  return {
    milestone: makeMilestone('D0', 'fixture_verified', STATUS.PASS),
    fixture,
  }
}

export function verifyJsSyntax(jsPath) {
  if (!jsPath || !existsSync(jsPath)) {
    return { ok: false, reason: `missing_js_file: ${jsPath}` }
  }
  const st = statSync(jsPath)
  if (!st.isFile() || st.size === 0) {
    return { ok: false, reason: `empty_js_file: ${jsPath}` }
  }
  const absPath = resolve(jsPath)
  const isMjs = absPath.endsWith('.mjs')
  const args = isMjs ? ['--check', absPath] : ['--input-type=module', '--check']
  const res = spawnSync(
    process.execPath,
    args,
    isMjs
      ? { encoding: 'utf8', timeout: 15_000 }
      : { encoding: 'utf8', timeout: 15_000, input: readFileSync(absPath, 'utf8') },
  )
  if (res.error) {
    return { ok: false, reason: `js_syntax_check_error: ${res.error.message}` }
  }
  if (res.status !== 0) {
    // For .js files that are CommonJS (not valid ESM), retry with --input-type=commonjs
    if (!isMjs) {
      const cjsRes = spawnSync(process.execPath, ['--input-type=commonjs', '--check'], {
        encoding: 'utf8',
        timeout: 15_000,
        input: readFileSync(absPath, 'utf8'),
      })
      if (!cjsRes.error && cjsRes.status === 0) {
        return { ok: true, reason: null }
      }
    }
    const detail = (res.stderr || res.stdout || '').trim().split('\n')[0] || 'syntax error'
    return { ok: false, reason: `broken_js_syntax: ${detail}` }
  }
  return { ok: true, reason: null }
}

export function verifyManifestStage({
  milestoneId,
  milestoneName,
  stage,
  workDir,
  stageDir,
  expectedIdentity,
  upstreamStatus,
  upstreamLabel,
  jsCheckPath = null,
}) {
  if (!stageDir) {
    return {
      milestone: makeMilestone(milestoneId, milestoneName, STATUS.NOT_RUN, {
        reason: `${stage}_dir_not_provided`,
      }),
      manifest_sha256: null,
    }
  }
  if (upstreamStatus !== STATUS.PASS) {
    return {
      milestone: makeMilestone(milestoneId, milestoneName, STATUS.BLOCKED, {
        reason: `upstream_${upstreamLabel}_status_${upstreamStatus.toLowerCase()}`,
      }),
      manifest_sha256: null,
    }
  }
  const absStageDir = resolve(stageDir)
  if (!existsSync(absStageDir)) {
    return {
      milestone: makeMilestone(milestoneId, milestoneName, STATUS.FAIL, {
        reason: `missing_${stage}_dir: ${absStageDir}`,
      }),
      manifest_sha256: null,
    }
  }
  if (!statSync(absStageDir).isDirectory()) {
    return {
      milestone: makeMilestone(milestoneId, milestoneName, STATUS.FAIL, {
        reason: `${stage}_path_not_a_directory: ${absStageDir}`,
      }),
      manifest_sha256: null,
    }
  }
  if (readdirSync(absStageDir).length === 0) {
    return {
      milestone: makeMilestone(milestoneId, milestoneName, STATUS.FAIL, {
        reason: `empty_directory: ${absStageDir}`,
      }),
      manifest_sha256: null,
    }
  }

  const mPath = stageManifestPath(workDir, stage)
  if (!existsSync(mPath)) {
    return {
      milestone: makeMilestone(milestoneId, milestoneName, STATUS.UNVERIFIED, {
        reason: `missing_manifest: ${mPath}`,
      }),
      manifest_sha256: null,
    }
  }

  if (!expectedIdentity) {
    return {
      milestone: makeMilestone(milestoneId, milestoneName, STATUS.UNVERIFIED, {
        reason: `missing_expected_identity_for_${stage}`,
      }),
      manifest_sha256: null,
    }
  }

  const check = validateStageReuse(workDir, stage, expectedIdentity, { stageDir: absStageDir })
  if (!check.ok) {
    return {
      milestone: makeMilestone(milestoneId, milestoneName, STATUS.FAIL, {
        reason: check.reason,
      }),
      manifest_sha256: null,
    }
  }

  if (jsCheckPath) {
    const jsCheck = verifyJsSyntax(jsCheckPath)
    if (!jsCheck.ok) {
      return {
        milestone: makeMilestone(milestoneId, milestoneName, STATUS.FAIL, {
          reason: jsCheck.reason,
        }),
        manifest_sha256: null,
      }
    }
  }

  return {
    milestone: makeMilestone(milestoneId, milestoneName, STATUS.PASS, {
      durationMs: check.timing?.duration_ms ?? null,
      details: {
        stage,
        manifest_schema: MANIFEST_SCHEMA,
        manifest_sha256: check.manifest_sha256,
        required_files: STAGE_CONTRACTS[stage].requiredFiles,
      },
    }),
    manifest_sha256: check.manifest_sha256,
  }
}

export function evaluateSqlMilestones({ sqlResult, wasmSha256, d2Status }) {
  const blockedOrNotRun = (status, reason) => ({
    D3: makeMilestone('D3', 'generated_js_loaded', status, { reason }),
    D4: makeMilestone('D4', 'runtime_initialized', status, { reason }),
    D5: makeMilestone('D5', 'connection_opened', status, { reason }),
    D6: makeMilestone('D6', 'ddl_and_load_completed', status, { reason }),
    D7: makeMilestone('D7', 'sql_queries_verified', status, { reason }),
    D8: makeMilestone('D8', 'teardown_completed', status, { reason }),
    startup_breakdown_ms: {
      module_require_ms: null,
      engine_load_ms: null,
      runtime_init_ms: null,
      connect_ms: null,
      first_query_ms: null,
    },
  })

  if (d2Status !== STATUS.PASS) {
    return blockedOrNotRun(STATUS.BLOCKED, `upstream_d2_status_${d2Status.toLowerCase()}`)
  }
  if (!sqlResult) {
    return blockedOrNotRun(STATUS.NOT_RUN, 'sql_workload_not_executed')
  }
  if (sqlResult.schema !== 'unwasm-phase20-duckdb-sql-v1') {
    return blockedOrNotRun(STATUS.FAIL, `invalid_sql_result_schema: ${sqlResult.schema ?? 'missing'}`)
  }
  if (wasmSha256 && sqlResult.wasm_sha256 !== wasmSha256) {
    return blockedOrNotRun(
      STATUS.FAIL,
      `sql_result_wasm_sha256_mismatch: actual=${sqlResult.wasm_sha256} expected=${wasmSha256}`,
    )
  }

  const timings = sqlResult.timings ?? {}
  const queries = Array.isArray(sqlResult.queries) ? sqlResult.queries : []
  const failures = Array.isArray(sqlResult.failures) ? sqlResult.failures : []

  const d3Ok = typeof timings.module_require_ms === 'number' && typeof timings.engine_load_ms === 'number'
  const D3 = makeMilestone('D3', 'generated_js_loaded', d3Ok ? STATUS.PASS : STATUS.FAIL, {
    durationMs: d3Ok ? timings.module_require_ms + timings.engine_load_ms : null,
    reason: d3Ok ? null : 'missing_module_load_timings',
  })

  const d4Ok = d3Ok && typeof timings.runtime_init_ms === 'number'
  const D4 = makeMilestone(
    'D4',
    'runtime_initialized',
    !d3Ok ? STATUS.BLOCKED : d4Ok ? STATUS.PASS : STATUS.FAIL,
    {
      durationMs: d4Ok ? timings.runtime_init_ms : null,
      reason: !d3Ok ? 'upstream_d3_not_passed' : d4Ok ? null : 'missing_runtime_init_timing',
    },
  )

  const d5Ok = d4Ok && typeof timings.connect_ms === 'number'
  const D5 = makeMilestone(
    'D5',
    'connection_opened',
    !d4Ok ? STATUS.BLOCKED : d5Ok ? STATUS.PASS : STATUS.FAIL,
    {
      durationMs: d5Ok ? timings.connect_ms : null,
      reason: !d4Ok ? 'upstream_d4_not_passed' : d5Ok ? null : 'missing_connect_timing',
    },
  )

  const setupOk = d5Ok && timings.setup !== null && typeof timings.setup === 'object'
  const D6 = makeMilestone(
    'D6',
    'ddl_and_load_completed',
    !d5Ok ? STATUS.BLOCKED : setupOk ? STATUS.PASS : STATUS.FAIL,
    {
      durationMs: setupOk && typeof timings.setup.total_ms === 'number' ? timings.setup.total_ms : null,
      reason: !d5Ok ? 'upstream_d5_not_passed' : setupOk ? null : 'missing_ddl_setup_timings',
    },
  )

  const queriesOk =
    setupOk && queries.length > 0 && failures.length === 0 && sqlResult.status === 'PASS'
  const D7 = makeMilestone(
    'D7',
    'sql_queries_verified',
    !setupOk ? STATUS.BLOCKED : queriesOk ? STATUS.PASS : STATUS.FAIL,
    {
      durationMs: null,
      reason: !setupOk
        ? 'upstream_d6_not_passed'
        : queries.length === 0
          ? 'no_sql_queries_executed'
          : failures.length > 0
            ? `sql_query_failures: ${failures.length}`
            : sqlResult.status !== 'PASS'
              ? `sql_workload_status_${sqlResult.status ?? 'unknown'}`
              : null,
      details: {
        queries_total: queries.length,
        failures_count: failures.length,
      },
    },
  )

  const teardownOk = d5Ok && typeof timings.teardown_ms === 'number'
  const D8 = makeMilestone(
    'D8',
    'teardown_completed',
    !d5Ok ? STATUS.BLOCKED : teardownOk ? STATUS.PASS : STATUS.FAIL,
    {
      durationMs: teardownOk ? timings.teardown_ms : null,
      reason: !d5Ok ? 'upstream_d5_not_passed' : teardownOk ? null : 'missing_teardown_timing',
    },
  )

  const firstQueryMs =
    queries.length > 0 && Array.isArray(queries[0].samples_ms) && typeof queries[0].samples_ms[0] === 'number'
      ? queries[0].samples_ms[0]
      : null

  return {
    D3,
    D4,
    D5,
    D6,
    D7,
    D8,
    startup_breakdown_ms: {
      module_require_ms: typeof timings.module_require_ms === 'number' ? timings.module_require_ms : null,
      engine_load_ms: typeof timings.engine_load_ms === 'number' ? timings.engine_load_ms : null,
      runtime_init_ms: typeof timings.runtime_init_ms === 'number' ? timings.runtime_init_ms : null,
      connect_ms: typeof timings.connect_ms === 'number' ? timings.connect_ms : null,
      first_query_ms: firstQueryMs,
    },
  }
}

export function evaluateDuckDbBench({
  wasm = null,
  expectedWasmSha256 = null,
  generatedDir = null,
  buildDir = null,
  splitDir = null,
  rawJs = null,
  minifiedJs = null,
  dataBin = null,
  manifestDir = null,
  expectedIdentity = null,
  sqlResultPath = null,
  sqlResult = null,
  runSql = false,
  packageDir = null,
  workDir = '/dev/shm',
  minFreeGb = 1.0,
} = {}) {
  const disk = checkDiskPreflight(workDir, Math.floor(minFreeGb * 1024 * 1024 * 1024))
  const mDir = manifestDir ? resolve(manifestDir) : resolve(workDir)

  // D0: Fixture verification
  const d0 = verifyWasmFixture(wasm, { expectedSha256: expectedWasmSha256 })

  // D1: Transpilation verification (never PASS on file existence/size alone)
  const d1Identity = expectedIdentity
    ? {
        ...expectedIdentity,
        input: {
          ...expectedIdentity.input,
          wasm_sha256: expectedIdentity.input?.wasm_sha256 ?? d0.fixture?.sha256,
          wasm_bytes: expectedIdentity.input?.wasm_bytes ?? d0.fixture?.bytes,
        },
        dependencies: {
          upstream_manifest_sha256: null,
        },
      }
    : null

  const d1 = verifyManifestStage({
    milestoneId: 'D1',
    milestoneName: 'transpilation_completed',
    stage: 'transpile',
    workDir: mDir,
    stageDir: generatedDir,
    expectedIdentity: d1Identity,
    upstreamStatus: d0.milestone.status,
    upstreamLabel: 'd0',
  })

  // D2: MoonBit JS build verification (moon-build + optional split-esm + JS syntax)
  let d2 = {
    milestone: makeMilestone('D2', 'moonbit_js_build_completed', STATUS.NOT_RUN, {
      reason: 'build_artifacts_not_provided',
    }),
    manifest_sha256: null,
  }
  const hasD2Inputs = Boolean(buildDir || splitDir || rawJs)
  if (hasD2Inputs) {
    if (d1.milestone.status !== STATUS.PASS) {
      d2 = {
        milestone: makeMilestone('D2', 'moonbit_js_build_completed', STATUS.BLOCKED, {
          reason: `upstream_d1_status_${d1.milestone.status.toLowerCase()}`,
        }),
        manifest_sha256: null,
      }
    } else if (!buildDir && !splitDir) {
      // Only rawJs was provided without a stage directory or manifest -> UNVERIFIED (or FAIL if broken JS)
      const jsCheck = verifyJsSyntax(rawJs)
      d2 = {
        milestone: makeMilestone(
          'D2',
          'moonbit_js_build_completed',
          jsCheck.ok ? STATUS.UNVERIFIED : STATUS.FAIL,
          {
            reason: jsCheck.ok ? 'missing_manifest_for_raw_js' : jsCheck.reason,
          },
        ),
        manifest_sha256: null,
      }
    } else {
      const moonBuildIdentity = d1Identity
        ? {
            ...d1Identity,
            dependencies: {
              upstream_manifest_sha256: d1.manifest_sha256,
            },
          }
        : null
      const moonBuildRes = buildDir
        ? verifyManifestStage({
            milestoneId: 'D2',
            milestoneName: 'moonbit_js_build_completed',
            stage: 'moon-build',
            workDir: mDir,
            stageDir: buildDir,
            expectedIdentity: moonBuildIdentity,
            upstreamStatus: d1.milestone.status,
            upstreamLabel: 'd1',
            jsCheckPath: rawJs,
          })
        : null

      if (moonBuildRes && moonBuildRes.milestone.status !== STATUS.PASS) {
        d2 = moonBuildRes
      } else if (splitDir) {
        const splitUpstreamHash = moonBuildRes ? moonBuildRes.manifest_sha256 : null
        const splitIdentity = d1Identity
          ? {
              ...d1Identity,
              dependencies: {
                upstream_manifest_sha256: splitUpstreamHash,
              },
            }
          : null
        const splitEntry = join(resolve(splitDir), 'index.mjs')
        d2 = verifyManifestStage({
          milestoneId: 'D2',
          milestoneName: 'moonbit_js_build_completed',
          stage: 'split-esm',
          workDir: mDir,
          stageDir: splitDir,
          expectedIdentity: splitIdentity,
          upstreamStatus: moonBuildRes ? moonBuildRes.milestone.status : d1.milestone.status,
          upstreamLabel: moonBuildRes ? 'moon_build' : 'd1',
          jsCheckPath: existsSync(splitEntry) ? splitEntry : rawJs,
        })
      } else if (moonBuildRes) {
        d2 = moonBuildRes
      }
    }
  }

  // D3-D8: Real SQL workload execution or result loading
  let loadedSql = sqlResult
  let sqlRunError = null
  if (!loadedSql && sqlResultPath) {
    const absSqlPath = resolve(sqlResultPath)
    if (existsSync(absSqlPath)) {
      try {
        loadedSql = JSON.parse(readFileSync(absSqlPath, 'utf8'))
      } catch (err) {
        sqlRunError = `corrupt_sql_result_json: ${err.message}`
      }
    } else {
      sqlRunError = `missing_sql_result_file: ${absSqlPath}`
    }
  } else if (!loadedSql && runSql && d2.milestone.status === STATUS.PASS) {
    if (!packageDir || !splitDir || !generatedDir || !wasm) {
      sqlRunError = 'run_sql_requires_wasm_generated_split_and_package_dir'
    } else {
      const tmpOut = join(mDir, 'duckdb_sql_workload.result.json')
      const res = spawnSync(
        process.execPath,
        [SQL_WORKLOAD_SCRIPT, resolve(wasm), resolve(generatedDir), resolve(splitDir), resolve(packageDir), tmpOut],
        { encoding: 'utf8', timeout: 600_000 },
      )
      if (existsSync(tmpOut)) {
        try {
          loadedSql = JSON.parse(readFileSync(tmpOut, 'utf8'))
        } catch (err) {
          sqlRunError = `corrupt_sql_workload_output: ${err.message}`
        }
      } else {
        sqlRunError = `sql_workload_failed: exit=${res.status} ${(res.stderr || '').slice(0, 300)}`
      }
    }
  }

  const sqlEval = sqlRunError
    ? {
        D3: makeMilestone('D3', 'generated_js_loaded', STATUS.FAIL, { reason: sqlRunError }),
        D4: makeMilestone('D4', 'runtime_initialized', STATUS.BLOCKED, { reason: 'upstream_d3_failed' }),
        D5: makeMilestone('D5', 'connection_opened', STATUS.BLOCKED, { reason: 'upstream_d3_failed' }),
        D6: makeMilestone('D6', 'ddl_and_load_completed', STATUS.BLOCKED, { reason: 'upstream_d3_failed' }),
        D7: makeMilestone('D7', 'sql_queries_verified', STATUS.BLOCKED, { reason: 'upstream_d3_failed' }),
        D8: makeMilestone('D8', 'teardown_completed', STATUS.BLOCKED, { reason: 'upstream_d3_failed' }),
        startup_breakdown_ms: {
          module_require_ms: null,
          engine_load_ms: null,
          runtime_init_ms: null,
          connect_ms: null,
          first_query_ms: null,
        },
      }
    : evaluateSqlMilestones({
        sqlResult: loadedSql,
        wasmSha256: d0.fixture?.sha256 ?? null,
        d2Status: d2.milestone.status,
      })

  const milestones = {
    D0: d0.milestone,
    D1: d1.milestone,
    D2: d2.milestone,
    D3: sqlEval.D3,
    D4: sqlEval.D4,
    D5: sqlEval.D5,
    D6: sqlEval.D6,
    D7: sqlEval.D7,
    D8: sqlEval.D8,
  }

  const artifacts = collectArtifactSizing({
    generatedDir,
    splitDir,
    rawJsPath: rawJs,
    minifiedJsPath: minifiedJs,
    dataBinPath: dataBin,
  })

  return {
    schema: 'unwasm-phase24-duckdb-bench-v2',
    timestamp_utc: new Date().toISOString(),
    node: process.version,
    disk_preflight: disk,
    fixture: d0.fixture,
    milestones,
    artifacts,
    startup_breakdown_ms: sqlEval.startup_breakdown_ms,
    notes: 'Milestones require verified stage manifests (unwasm-phase22-stage-manifest-v2) and real SQL execution via tools/phase20/duckdb_sql_workload.mjs.',
  }
}

function parseArgs(argv) {
  const opts = {
    wasm: null,
    expectedWasmSha256: null,
    generatedDir: null,
    buildDir: null,
    splitDir: null,
    rawJs: null,
    minifiedJs: null,
    dataBin: null,
    manifestDir: null,
    expectedIdentityFile: null,
    sqlResultPath: null,
    runSql: false,
    packageDir: null,
    workDir: '/dev/shm',
    out: null,
    minFreeGb: 1.0,
  }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--wasm') opts.wasm = argv[++i]
    else if (a === '--expected-wasm-sha256') opts.expectedWasmSha256 = argv[++i]
    else if (a === '--generated-dir') opts.generatedDir = argv[++i]
    else if (a === '--build-dir') opts.buildDir = argv[++i]
    else if (a === '--split-dir') opts.splitDir = argv[++i]
    else if (a === '--raw-js') opts.rawJs = argv[++i]
    else if (a === '--minified-js') opts.minifiedJs = argv[++i]
    else if (a === '--data-bin') opts.dataBin = argv[++i]
    else if (a === '--manifest-dir') opts.manifestDir = argv[++i]
    else if (a === '--expected-identity') opts.expectedIdentityFile = argv[++i]
    else if (a === '--sql-result') opts.sqlResultPath = argv[++i]
    else if (a === '--run-sql') opts.runSql = true
    else if (a === '--package-dir') opts.packageDir = argv[++i]
    else if (a === '--work-dir') opts.workDir = argv[++i]
    else if (a === '--out') opts.out = argv[++i]
    else if (a === '--min-free-gb') opts.minFreeGb = Number(argv[++i])
    else throw new Error(`unknown option: ${a}`)
  }
  return opts
}

function main() {
  const opts = parseArgs(process.argv.slice(2))
  let expectedIdentity = null
  if (opts.expectedIdentityFile) {
    expectedIdentity = JSON.parse(readFileSync(resolve(opts.expectedIdentityFile), 'utf8'))
  }
  const report = evaluateDuckDbBench({ ...opts, expectedIdentity })
  const json = JSON.stringify(report, null, 2)
  if (opts.out) writeFileSync(resolve(opts.out), json + '\n')
  else process.stdout.write(json + '\n')
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main()
}
