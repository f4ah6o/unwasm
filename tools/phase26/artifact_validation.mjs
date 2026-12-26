// Phase 26 shared artifact & stage-chain integrity validation library.
//
// Builds on tools/phase20/manifest.mjs (unwasm-phase22-stage-manifest-v2) and
// adds:
//   - Explicit status enum: PASS, FAIL, REUSED_VERIFIED, UNVERIFIED, NOT_RUN, BLOCKED
//   - Runtime dependency hash verification (e.g. emscripten-core.mjs, emscripten-host.mjs)
//   - Wasm binary header/section validation and JS syntax verification
//   - Strict separation of fresh_duration_ms (null on reuse) vs historical_duration_ms
//   - Strict D0 -> D1 -> D2 dependency chain validation preventing mixed-generation reuse
//
// Node 18+ compatible (avoids import.meta.dirname).
import { spawnSync } from 'node:child_process'
import { createHash, randomUUID } from 'node:crypto'
import { existsSync, rmSync, renameSync, mkdirSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { sha256File } from '../phase20/lib.mjs'
import {
  MANIFEST_SCHEMA,
  STAGE_CONTRACTS,
  acquireBenchLock,
  collectSourceIdentity,
  getStageContract,
  hashDirectoryTree,
  readStageManifest,
  stageManifestPath,
  validateManifestStructure,
  validateStageReuse,
  writeStageManifest,
} from '../phase20/manifest.mjs'

export {
  MANIFEST_SCHEMA,
  STAGE_CONTRACTS,
  acquireBenchLock,
  collectSourceIdentity,
  getStageContract,
  hashDirectoryTree,
  readStageManifest,
  stageManifestPath,
  validateManifestStructure,
  validateStageReuse,
  writeStageManifest,
}

const __dirname = dirname(fileURLToPath(import.meta.url))
export const DEFAULT_RUNTIME_DEP_PATHS = Object.freeze([
  'tools/duckdb_legacy_eh/emscripten-core.mjs',
  'tools/duckdb_legacy_eh/emscripten-host.mjs',
])

const SHA256_RE = /^[0-9a-f]{64}$/

export const STAGE_STATUS = Object.freeze({
  PASS: 'PASS',
  FAIL: 'FAIL',
  REUSED_VERIFIED: 'REUSED_VERIFIED',
  UNVERIFIED: 'UNVERIFIED',
  NOT_RUN: 'NOT_RUN',
  BLOCKED: 'BLOCKED',
})

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
}

function isSha256(v) {
  return typeof v === 'string' && SHA256_RE.test(v)
}

function isFiniteNonNeg(v) {
  return typeof v === 'number' && Number.isFinite(v) && v >= 0
}

export function isPassingStatus(status) {
  return status === STAGE_STATUS.PASS || status === STAGE_STATUS.REUSED_VERIFIED
}

/**
 * Construct a standardized milestone/stage result.
 * Enforces the Phase 26 timing contract: reused stages NEVER report duration 0;
 * fresh_duration_ms is always null when reused, and historical_duration_ms
 * carries the verified manifest's recorded duration (or null).
 */
export function makeStageResult({
  id = null,
  name = null,
  stage = null,
  status,
  reused = false,
  freshDurationMs = null,
  historicalDurationMs = null,
  manifestSha256 = null,
  reason = null,
  details = null,
}) {
  const isReused = Boolean(reused) || status === STAGE_STATUS.REUSED_VERIFIED
  const fresh = isReused ? null : isFiniteNonNeg(freshDurationMs) ? freshDurationMs : null
  const historical = isReused
    ? isFiniteNonNeg(historicalDurationMs)
      ? historicalDurationMs
      : null
    : null
  const out = {
    ...(id !== null ? { id } : {}),
    ...(name !== null ? { name } : {}),
    ...(stage !== null ? { stage } : {}),
    status,
    reached: isPassingStatus(status),
    reused: isReused,
    fresh_duration_ms: fresh,
    historical_duration_ms: historical,
    duration_ms: isReused ? null : fresh,
    manifest_sha256: manifestSha256 ?? null,
    reason: reason ?? null,
  }
  if (details !== null) out.details = details
  return out
}

/**
 * Validate WebAssembly binary magic (\0asm), version (1), and section framing.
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

/**
 * Verify a Wasm fixture file (D0): existence, valid binary framing, SHA-256, and byte size.
 */
export function verifyWasmFixtureFile(
  wasmPath,
  { expectedSha256 = null, expectedBytes = null, milestoneId = 'D0', milestoneName = 'fixture_verified' } = {},
) {
  if (!wasmPath) {
    return {
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        status: STAGE_STATUS.NOT_RUN,
        reason: 'wasm_path_not_provided',
      }),
      fixture: null,
    }
  }
  const absPath = resolve(wasmPath)
  if (!existsSync(absPath)) {
    return {
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        status: STAGE_STATUS.FAIL,
        reason: `missing_wasm_file: ${absPath}`,
      }),
      fixture: null,
    }
  }
  const st = statSync(absPath)
  if (!st.isFile()) {
    return {
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        status: STAGE_STATUS.FAIL,
        reason: `wasm_path_not_a_file: ${absPath}`,
      }),
      fixture: null,
    }
  }
  const buf = readFileSync(absPath)
  const sha256 = createHash('sha256').update(buf).digest('hex')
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
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        status: STAGE_STATUS.FAIL,
        reason: wasmCheck.reason,
      }),
      fixture,
    }
  }
  if (expectedSha256 && sha256 !== expectedSha256) {
    return {
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        status: STAGE_STATUS.FAIL,
        reason: `wasm_sha256_mismatch: actual=${sha256} expected=${expectedSha256}`,
      }),
      fixture,
    }
  }
  if (expectedBytes !== null && expectedBytes !== undefined && buf.length !== expectedBytes) {
    return {
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        status: STAGE_STATUS.FAIL,
        reason: `wasm_bytes_mismatch: actual=${buf.length} expected=${expectedBytes}`,
      }),
      fixture,
    }
  }
  return {
    milestone: makeStageResult({
      id: milestoneId,
      name: milestoneName,
      status: STAGE_STATUS.PASS,
    }),
    fixture,
  }
}

/**
 * Syntax-check a JS/MJS file using `node --check`. Rejects missing, empty, or corrupted JS.
 */
export function verifyJsSyntax(jsPath) {
  if (!jsPath || !existsSync(jsPath)) {
    return { ok: false, reason: `missing_js_file: ${jsPath}` }
  }
  const st = statSync(jsPath)
  if (!st.isFile() || st.size === 0) {
    return { ok: false, reason: `empty_js_file: ${jsPath}` }
  }
  const absPath = resolve(jsPath)
  const content = readFileSync(absPath, 'utf8')
  if (content.trim().length === 0) {
    return { ok: false, reason: `empty_js_file: ${jsPath}` }
  }
  const isMjs = absPath.endsWith('.mjs')
  const args = isMjs ? ['--check', absPath] : ['--input-type=module', '--check']
  const res = spawnSync(
    process.execPath,
    args,
    isMjs
      ? { encoding: 'utf8', timeout: 15_000 }
      : { encoding: 'utf8', timeout: 15_000, input: content },
  )
  if (res.error) {
    return { ok: false, reason: `js_syntax_check_error: ${res.error.message}` }
  }
  if (res.status !== 0) {
    if (!isMjs) {
      const cjsRes = spawnSync(process.execPath, ['--input-type=commonjs', '--check'], {
        encoding: 'utf8',
        timeout: 15_000,
        input: content,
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

/**
 * Validate that a generated transpile directory contains genuine unwasm output
 * (not an unrelated MoonBit module that happens to have moon.mod.json).
 */
export function verifyTranspileOutputStructure(stageDir) {
  const contract = getStageContract('transpile')
  for (const rel of contract.requiredFiles) {
    const full = join(stageDir, rel)
    if (!existsSync(full) || !statSync(full).isFile()) {
      return { ok: false, reason: `missing_transpile_required_file: ${rel}` }
    }
  }
  const metaPath = join(stageDir, 'w2m_meta.json')
  try {
    const parsed = JSON.parse(readFileSync(metaPath, 'utf8'))
    if (!isPlainObject(parsed)) {
      return { ok: false, reason: 'invalid_w2m_meta_json: expected object' }
    }
  } catch (err) {
    return { ok: false, reason: `corrupt_w2m_meta_json: ${err.message}` }
  }
  return { ok: true, reason: null }
}

/**
 * Compute SHA-256 hashes for all declared runtime dependency files.
 */
export function collectRuntimeDependencyHashes(repoRoot, relPaths = DEFAULT_RUNTIME_DEP_PATHS) {
  const rootAbs = resolve(repoRoot)
  const hashes = {}
  const missing = []
  for (const rel of relPaths) {
    const norm = rel.replaceAll('\\', '/')
    const full = join(rootAbs, norm)
    if (!existsSync(full) || !statSync(full).isFile()) {
      missing.push(norm)
    } else {
      hashes[norm] = sha256File(full)
    }
  }
  return {
    ok: missing.length === 0,
    hashes,
    missing,
  }
}

/**
 * Compare manifest.runtime_deps against expected runtime dependency hashes.
 */
export function verifyRuntimeDependencies(manifest, expectedRuntimeDeps, { required = false } = {}) {
  if (!expectedRuntimeDeps) {
    if (required) {
      return { ok: false, reason: 'missing_expected_runtime_deps' }
    }
    return { ok: true, reason: null }
  }
  if (!isPlainObject(expectedRuntimeDeps)) {
    return { ok: false, reason: 'invalid_expected_runtime_deps' }
  }
  const actual = manifest?.runtime_deps
  if (!isPlainObject(actual)) {
    return { ok: false, reason: 'missing_manifest_runtime_deps' }
  }
  const expectedKeys = Object.keys(expectedRuntimeDeps).sort()
  const actualKeys = Object.keys(actual).sort()
  for (const k of expectedKeys) {
    if (!(k in actual)) {
      return { ok: false, reason: `missing_runtime_dep_in_manifest: ${k}` }
    }
    if (!isSha256(actual[k])) {
      return { ok: false, reason: `invalid_runtime_dep_hash_in_manifest: ${k}` }
    }
    if (actual[k] !== expectedRuntimeDeps[k]) {
      return {
        ok: false,
        reason: `runtime_dep_mismatch: ${k} manifest=${actual[k]} expected=${expectedRuntimeDeps[k]}`,
      }
    }
  }
  for (const k of actualKeys) {
    if (!(k in expectedRuntimeDeps)) {
      return { ok: false, reason: `unexpected_runtime_dep_in_manifest: ${k}` }
    }
  }
  return { ok: true, reason: null }
}

/**
 * Probe compiler binary hash and MoonBit toolchain versions.
 */
export function collectCompilerIdentity({
  binaryPath,
  target = 'js',
  buildProfile = 'release',
  moonCmd = 'moon',
} = {}) {
  const absBin = binaryPath ? resolve(binaryPath) : null
  const binaryExists = Boolean(absBin && existsSync(absBin) && statSync(absBin).isFile())
  const binarySha256 = binaryExists ? sha256File(absBin) : null

  const readVersion = (cmd, args) => {
    const res = spawnSync(cmd, args, { encoding: 'utf8', timeout: 10_000 })
    if (res.error || res.status !== 0) return null
    return (res.stdout || res.stderr || '').trim().split('\n')[0] || null
  }

  return {
    binary_path: absBin,
    binary_sha256: binarySha256,
    moon_version: readVersion(moonCmd, ['version']),
    moonc_version: readVersion('moonc', ['-v']) ?? readVersion(moonCmd, ['version', '--all']),
    target,
    build_profile: buildProfile,
  }
}

/**
 * Build a complete expected identity object for stage manifest creation & reuse validation.
 */
export function buildExpectedStageIdentity({
  source,
  input,
  compiler,
  config,
  runtimeDeps = null,
  upstreamManifestSha256 = null,
}) {
  return {
    source,
    input,
    compiler,
    config,
    ...(runtimeDeps !== null ? { runtime_deps: runtimeDeps } : {}),
    dependencies: {
      upstream_manifest_sha256: upstreamManifestSha256,
    },
  }
}

/**
 * Extract historical duration_ms from a verified manifest without fabricating 0.
 */
export function extractManifestHistoricalDurationMs(manifest) {
  if (!isPlainObject(manifest?.timing)) return null
  if (isFiniteNonNeg(manifest.timing.duration_ms)) return manifest.timing.duration_ms
  if (isFiniteNonNeg(manifest.timing.wall_ms)) return manifest.timing.wall_ms
  return null
}

/**
 * Write a verified complete stage manifest atomically (via tools/phase20/manifest.mjs).
 */
export function recordCompletedStageManifest({
  workDir,
  stage,
  stageDir,
  identity,
  durationMs = null,
  timing = null,
  extra = {},
}) {
  const artifacts = hashDirectoryTree(stageDir, { stage })
  const timingRecord = {
    ...(isPlainObject(timing) ? timing : {}),
    duration_ms: isFiniteNonNeg(durationMs) ? durationMs : null,
  }
  const manifestPayload = {
    status: 'complete',
    completed_at_utc: new Date().toISOString(),
    source: identity.source,
    input: identity.input,
    compiler: identity.compiler,
    config: identity.config,
    ...(identity.runtime_deps !== undefined ? { runtime_deps: identity.runtime_deps } : {}),
    dependencies: identity.dependencies,
    artifacts: {
      root: resolve(stageDir),
      ...artifacts,
    },
    timing: timingRecord,
    ...extra,
  }
  return writeStageManifest(workDir, stage, manifestPayload)
}

/**
 * Validate reuse of a previously built stage directory using full manifest identity,
 * runtime dependency hashes, tree hash, completion marker, and JS/MoonBit sanity checks.
 *
 * Returns a standardized result with:
 *   - status: 'REUSED_VERIFIED' | 'FAIL' | 'UNVERIFIED'
 *   - reused: true | false
 *   - fresh_duration_ms: always null when reused
 *   - historical_duration_ms: verified manifest duration or null (never 0-faked)
 */
export function verifyStageArtifactReuse({
  workDir,
  stage,
  stageDir,
  expectedIdentity,
  stderrPath = null,
  jsCheckPath = null,
  requireRuntimeDeps = false,
  checkSplitJs = true,
  milestoneId = null,
  milestoneName = null,
}) {
  if (!stageDir || !existsSync(stageDir)) {
    return {
      ok: false,
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        stage,
        status: STAGE_STATUS.FAIL,
        reason: `stage directory missing: ${stageDir}`,
      }),
      manifest: null,
      manifest_sha256: null,
      timing: null,
    }
  }
  if (!statSync(stageDir).isDirectory()) {
    return {
      ok: false,
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        stage,
        status: STAGE_STATUS.FAIL,
        reason: `stage path is not a directory: ${stageDir}`,
      }),
      manifest: null,
      manifest_sha256: null,
      timing: null,
    }
  }
  if (readdirSync(stageDir).length === 0) {
    return {
      ok: false,
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        stage,
        status: STAGE_STATUS.FAIL,
        reason: `empty stage directory: ${stageDir}`,
      }),
      manifest: null,
      manifest_sha256: null,
      timing: null,
    }
  }

  const mPath = stageManifestPath(workDir, stage)
  if (!existsSync(mPath)) {
    return {
      ok: false,
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        stage,
        status: STAGE_STATUS.UNVERIFIED,
        reason: `missing manifest for stage '${stage}' (${mPath})`,
      }),
      manifest: null,
      manifest_sha256: null,
      timing: null,
    }
  }

  if (!expectedIdentity) {
    return {
      ok: false,
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        stage,
        status: STAGE_STATUS.UNVERIFIED,
        reason: `missing expected identity for stage '${stage}'`,
      }),
      manifest: null,
      manifest_sha256: null,
      timing: null,
    }
  }

  const reuse = validateStageReuse(workDir, stage, expectedIdentity, {
    stageDir: resolve(stageDir),
    stderrPath,
  })
  if (!reuse.ok) {
    return {
      ok: false,
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        stage,
        status: STAGE_STATUS.FAIL,
        reason: reuse.reason,
      }),
      manifest: null,
      manifest_sha256: null,
      timing: null,
    }
  }

  // Verify runtime dependency hashes when expected or required.
  const depCheck = verifyRuntimeDependencies(reuse.manifest, expectedIdentity.runtime_deps ?? null, {
    required: requireRuntimeDeps,
  })
  if (!depCheck.ok) {
    return {
      ok: false,
      milestone: makeStageResult({
        id: milestoneId,
        name: milestoneName,
        stage,
        status: STAGE_STATUS.FAIL,
        reason: depCheck.reason,
      }),
      manifest: null,
      manifest_sha256: null,
      timing: null,
    }
  }

  // Stage-specific structural checks.
  if (stage === 'transpile') {
    const tCheck = verifyTranspileOutputStructure(stageDir)
    if (!tCheck.ok) {
      return {
        ok: false,
        milestone: makeStageResult({
          id: milestoneId,
          name: milestoneName,
          stage,
          status: STAGE_STATUS.FAIL,
          reason: tCheck.reason,
        }),
        manifest: null,
        manifest_sha256: null,
        timing: null,
      }
    }
  }

  if (stage === 'split-esm' && checkSplitJs) {
    const indexPath = join(resolve(stageDir), 'index.mjs')
    const idxCheck = verifyJsSyntax(indexPath)
    if (!idxCheck.ok) {
      return {
        ok: false,
        milestone: makeStageResult({
          id: milestoneId,
          name: milestoneName,
          stage,
          status: STAGE_STATUS.FAIL,
          reason: idxCheck.reason,
        }),
        manifest: null,
        manifest_sha256: null,
        timing: null,
      }
    }
    const indexText = readFileSync(indexPath, 'utf8')
    for (const match of indexText.matchAll(/['"]\.\/(chunk_[^'"]+\.mjs)['"]/g)) {
      const chunkPath = join(resolve(stageDir), match[1])
      const cCheck = verifyJsSyntax(chunkPath)
      if (!cCheck.ok) {
        return {
          ok: false,
          milestone: makeStageResult({
            id: milestoneId,
            name: milestoneName,
            stage,
            status: STAGE_STATUS.FAIL,
            reason: cCheck.reason,
          }),
          manifest: null,
          manifest_sha256: null,
          timing: null,
        }
      }
    }
  }

  if (jsCheckPath) {
    const jsCheck = verifyJsSyntax(jsCheckPath)
    if (!jsCheck.ok) {
      return {
        ok: false,
        milestone: makeStageResult({
          id: milestoneId,
          name: milestoneName,
          stage,
          status: STAGE_STATUS.FAIL,
          reason: jsCheck.reason,
        }),
        manifest: null,
        manifest_sha256: null,
        timing: null,
      }
    }
  }

  const historicalDurationMs = extractManifestHistoricalDurationMs(reuse.manifest)
  return {
    ok: true,
    milestone: makeStageResult({
      id: milestoneId,
      name: milestoneName,
      stage,
      status: STAGE_STATUS.REUSED_VERIFIED,
      reused: true,
      freshDurationMs: null,
      historicalDurationMs,
      manifestSha256: reuse.manifest_sha256,
      details: {
        stage,
        manifest_schema: MANIFEST_SCHEMA,
        manifest_sha256: reuse.manifest_sha256,
        required_files: STAGE_CONTRACTS[stage].requiredFiles,
      },
    }),
    manifest: reuse.manifest,
    manifest_sha256: reuse.manifest_sha256,
    timing: reuse.timing,
  }
}

/**
 * Validate the full D0 -> D1 -> D2 dependency chain.
 * If D1 was regenerated or its manifest SHA-256 differs from what D2 recorded,
 * D2 MUST NOT be reused.
 */
export function validateStageChain({
  workDir,
  wasmPath,
  expectedWasmSha256 = null,
  expectedWasmBytes = null,
  generatedDir = null,
  buildDir = null,
  splitDir = null,
  expectedIdentity = null,
  requireRuntimeDeps = false,
  jsCheckPath = null,
  checkSplitJs = true,
}) {
  // D0: Fixture
  const d0 = verifyWasmFixtureFile(wasmPath, { expectedSha256: expectedWasmSha256, expectedBytes: expectedWasmBytes })
  if (!isPassingStatus(d0.milestone.status)) {
    return {
      D0: d0.milestone,
      D1: makeStageResult({
        id: 'D1',
        name: 'transpilation_completed',
        stage: 'transpile',
        status: STAGE_STATUS.BLOCKED,
        reason: `upstream_d0_status_${d0.milestone.status.toLowerCase()}`,
      }),
      D2: makeStageResult({
        id: 'D2',
        name: 'moonbit_js_build_completed',
        stage: splitDir ? 'split-esm' : 'moon-build',
        status: STAGE_STATUS.BLOCKED,
        reason: `upstream_d0_status_${d0.milestone.status.toLowerCase()}`,
      }),
      fixture: d0.fixture,
      d1_manifest_sha256: null,
      d2_manifest_sha256: null,
    }
  }

  // D1: Transpile
  const d1Identity = expectedIdentity
    ? {
        ...expectedIdentity,
        input: {
          ...expectedIdentity.input,
          wasm_sha256: expectedIdentity.input?.wasm_sha256 ?? d0.fixture.sha256,
          wasm_bytes: expectedIdentity.input?.wasm_bytes ?? d0.fixture.bytes,
        },
        dependencies: {
          upstream_manifest_sha256: null,
        },
      }
    : null

  const d1 = generatedDir
    ? verifyStageArtifactReuse({
        workDir,
        stage: 'transpile',
        stageDir: generatedDir,
        expectedIdentity: d1Identity,
        requireRuntimeDeps,
        milestoneId: 'D1',
        milestoneName: 'transpilation_completed',
      })
    : {
        ok: false,
        milestone: makeStageResult({
          id: 'D1',
          name: 'transpilation_completed',
          stage: 'transpile',
          status: STAGE_STATUS.NOT_RUN,
          reason: 'transpile_dir_not_provided',
        }),
        manifest_sha256: null,
      }

  if (!isPassingStatus(d1.milestone.status)) {
    return {
      D0: d0.milestone,
      D1: d1.milestone,
      D2: makeStageResult({
        id: 'D2',
        name: 'moonbit_js_build_completed',
        stage: splitDir ? 'split-esm' : 'moon-build',
        status: STAGE_STATUS.BLOCKED,
        reason: `upstream_d1_status_${d1.milestone.status.toLowerCase()}`,
      }),
      fixture: d0.fixture,
      d1_manifest_sha256: null,
      d2_manifest_sha256: null,
    }
  }

  // D2: moon-build (optional) -> split-esm (optional)
  let d2 = {
    ok: false,
    milestone: makeStageResult({
      id: 'D2',
      name: 'moonbit_js_build_completed',
      stage: 'split-esm',
      status: STAGE_STATUS.NOT_RUN,
      reason: 'build_artifacts_not_provided',
    }),
    manifest_sha256: null,
  }

  let upstreamForSplit = d1.manifest_sha256
  if (buildDir) {
    const mbIdentity = d1Identity
      ? {
          ...d1Identity,
          dependencies: {
            upstream_manifest_sha256: d1.manifest_sha256,
          },
        }
      : null
    const mbRes = verifyStageArtifactReuse({
      workDir,
      stage: 'moon-build',
      stageDir: buildDir,
      expectedIdentity: mbIdentity,
      requireRuntimeDeps,
      jsCheckPath: splitDir ? null : jsCheckPath,
      milestoneId: 'D2',
      milestoneName: 'moonbit_js_build_completed',
    })
    d2 = mbRes
    if (!mbRes.ok) {
      return {
        D0: d0.milestone,
        D1: d1.milestone,
        D2: d2.milestone,
        fixture: d0.fixture,
        d1_manifest_sha256: d1.manifest_sha256,
        d2_manifest_sha256: null,
      }
    }
    upstreamForSplit = mbRes.manifest_sha256
  }

  if (splitDir) {
    const splitIdentity = d1Identity
      ? {
          ...d1Identity,
          dependencies: {
            upstream_manifest_sha256: upstreamForSplit,
          },
        }
      : null
    d2 = verifyStageArtifactReuse({
      workDir,
      stage: 'split-esm',
      stageDir: splitDir,
      expectedIdentity: splitIdentity,
      requireRuntimeDeps,
      jsCheckPath,
      checkSplitJs,
      milestoneId: 'D2',
      milestoneName: 'moonbit_js_build_completed',
    })
  }

  return {
    D0: d0.milestone,
    D1: d1.milestone,
    D2: d2.milestone,
    fixture: d0.fixture,
    d1_manifest_sha256: d1.manifest_sha256,
    d2_manifest_sha256: d2.manifest_sha256,
  }
}

export const PHASE26_ARTIFACT_DIR = __dirname


/**
 * Execute a stage build in an isolated staging directory and atomically swap it
 * into `targetDir` only after pre-publish validation succeeds.
 * On failure, the previous `targetDir` (if any) is preserved untouched and
 * rollback errors are reported explicitly.
 */
export function runStageBuildAtomic({
  targetDir,
  buildFn,
  verifyFn = null,
  recordManifestFn = null,
}) {
  const absTarget = resolve(targetDir)
  const parentDir = dirname(absTarget)
  mkdirSync(parentDir, { recursive: true })
  const tag = `${process.pid}.${randomUUID()}`
  const stagingDir = `${absTarget}.staging.${tag}`
  const backupDir = `${absTarget}.backup.${tag}`
  mkdirSync(stagingDir, { recursive: true })
  try {
    const buildResult = buildFn(stagingDir)
    if (verifyFn) {
      const vr = verifyFn(stagingDir, buildResult)
      if (vr && vr.ok === false) {
        throw new Error(`pre-publish verification failed: ${(vr.reasons || [vr.reason || 'unknown']).join('; ')}`)
      }
    }
    const hadExisting = existsSync(absTarget)
    if (hadExisting) {
      renameSync(absTarget, backupDir)
    }
    try {
      renameSync(stagingDir, absTarget)
      if (recordManifestFn) {
        recordManifestFn(absTarget, buildResult)
      }
    } catch (swapErr) {
      let rollbackNote = ''
      if (hadExisting && existsSync(backupDir)) {
        try {
          if (existsSync(absTarget)) rmSync(absTarget, { recursive: true, force: true })
          renameSync(backupDir, absTarget)
          rollbackNote = ' (rolled back to previous artifact)'
        } catch (rbErr) {
          rollbackNote = ` (ROLLBACK FAILED: ${rbErr.message}; previous artifact preserved at ${backupDir})`
        }
      }
      throw new Error(`atomic stage publish failed: ${swapErr.message}${rollbackNote}`)
    }
    if (hadExisting && existsSync(backupDir)) {
      rmSync(backupDir, { recursive: true, force: true })
    }
    return { ok: true, targetDir: absTarget, buildResult }
  } catch (err) {
    if (existsSync(stagingDir)) {
      try { rmSync(stagingDir, { recursive: true, force: true }) } catch {}
    }
    throw err
  }
}
