// Stage manifest, cache integrity validation, benchmark exclusion lock,
// system telemetry, and generated-function reverse-mapping helpers for
// Phase 22 benchmark reproducibility.
import { spawnSync } from 'node:child_process'
import { createHash, randomUUID } from 'node:crypto'
import {
  closeSync,
  existsSync,
  linkSync,
  lstatSync,
  mkdirSync,
  openSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  renameSync,
  statfsSync,
  statSync,
  unlinkSync,
  writeFileSync,
  writeSync,
} from 'node:fs'
import { cpus, freemem, hostname, loadavg, platform, totalmem } from 'node:os'
import { dirname, isAbsolute, join, relative, resolve } from 'node:path'
import { sha256File, sha256Hex } from './lib.mjs'

export const MANIFEST_SCHEMA = 'unwasm-phase22-stage-manifest-v2'
export const LOCK_FILENAME = '.bench.lock'

const SHA256_RE = /^[0-9a-f]{64}$/
const GIT_SHA_RE = /^[0-9a-f]{40}$/
const RECOVER_LOCK_STALE_MS = 30_000

// Single source of truth for stage hashing, exclusions, and required outputs.
// Both manifest creation and reuse validation MUST consult STAGE_CONTRACTS so
// the hashed file set and required artifacts can never diverge (R22-03 / R22-04).
//
// Excluded non-runtime metadata policy:
// - transpile: excludes build dirs (_build, node_modules, .git) and transient
//   logs/temp files (.log, .tmp, .DS_Store).
// - moon-build: hashes only .core, .js, and .wasm artifacts that determine
//   downstream split-esm and runtime execution. Interface caches (.mi),
//   dependency files (.d), source maps (.map), and build logs (.log) are
//   explicitly excluded.
// - split-esm: hashes runtime .mjs, .js, .json, and .wasm outputs; excludes
//   source maps (.map), logs (.log), and temp files (.tmp).
export const STAGE_CONTRACTS = Object.freeze({
  transpile: Object.freeze({
    excludeDirs: Object.freeze(['_build', 'node_modules', '.git']),
    pred: (_full, name, _rel) => !name.endsWith('.log') && !name.endsWith('.tmp') && name !== '.DS_Store',
    requiredFiles: Object.freeze(['moon.mod', 'w2m_meta.json', 'boot/module.mbt', 'boot/register.mbt']),
    requiresUpstream: false,
    description: 'Generated MoonBit sources and package metadata; excludes _build, node_modules, .git, .log, .tmp.',
  }),
  'moon-build': Object.freeze({
    excludeDirs: Object.freeze([]),
    pred: (_full, name, _rel) => name.endsWith('.core') || name.endsWith('.js') || name.endsWith('.wasm'),
    requiredFiles: Object.freeze(['rt/rt.core']),
    requiresUpstream: true,
    description: 'Compiled .core/.js/.wasm artifacts only; excludes .mi interface caches, .d, .map, and .log files.',
  }),
  'split-esm': Object.freeze({
    excludeDirs: Object.freeze([]),
    pred: (_full, name, _rel) =>
      name.endsWith('.mjs') || name.endsWith('.js') || name.endsWith('.json') || name.endsWith('.wasm'),
    requiredFiles: Object.freeze(['index.mjs']),
    requiresUpstream: true,
    description: 'Split ESM runtime .mjs/.js/.json/.wasm outputs; excludes .map, .log, and .tmp files.',
  }),
})

export function getStageContract(stage) {
  const contract = STAGE_CONTRACTS[stage]
  if (!contract) {
    throw new Error(`unknown stage '${stage}' (expected one of: ${Object.keys(STAGE_CONTRACTS).join(', ')})`)
  }
  return contract
}

function cmpCodeUnit(a, b) {
  return a < b ? -1 : a > b ? 1 : 0
}

function isPlainObject(v) {
  return v !== null && typeof v === 'object' && !Array.isArray(v)
}

function isNonEmptyString(v) {
  return typeof v === 'string' && v.length > 0
}

function isSha256(v) {
  return typeof v === 'string' && SHA256_RE.test(v)
}

function isStringArray(v) {
  return Array.isArray(v) && v.every((x) => typeof x === 'string')
}

function isSafeRelPath(p) {
  if (!isNonEmptyString(p)) return false
  if (p.includes('\0') || p.includes('\\') || isAbsolute(p)) return false
  const parts = p.split('/')
  return parts.every((seg) => seg.length > 0 && seg !== '.' && seg !== '..')
}

function readProcMeminfo() {
  try {
    const text = readFileSync('/proc/meminfo', 'utf8')
    const out = {}
    for (const line of text.split('\n')) {
      const m = line.match(/^(\w+):\s+(\d+)\s+kB/)
      if (m) out[m[1]] = Number(m[2]) * 1024
    }
    return out
  } catch {
    return null
  }
}

function readMacMemoryStats() {
  let availableRam = null
  let swapUsed = null
  try {
    const vm = spawnSync('vm_stat', [], { encoding: 'utf8' })
    if (vm.status === 0 && vm.stdout) {
      const pageMatch = vm.stdout.match(/page size of (\d+) bytes/)
      const pageSize = pageMatch ? Number(pageMatch[1]) : 4096
      const pages = (label) => {
        const m = vm.stdout.match(new RegExp(`${label}:\\s+(\\d+)\\.`))
        return m ? Number(m[1]) : 0
      }
      const availPages = pages('Pages free') + pages('Pages inactive') + pages('Pages speculative')
      if (availPages > 0) availableRam = availPages * pageSize
    }
  } catch {}
  try {
    const sw = spawnSync('sysctl', ['-n', 'vm.swapusage'], { encoding: 'utf8' })
    if (sw.status === 0 && sw.stdout) {
      const m = sw.stdout.match(/used\s*=\s*([\d.]+)([KMG])/)
      if (m) {
        const mult = m[2] === 'G' ? 1024 ** 3 : m[2] === 'M' ? 1024 ** 2 : 1024
        swapUsed = Math.round(Number(m[1]) * mult)
      }
    }
  } catch {}
  return { availableRam, swapUsed }
}

export function collectSystemTelemetry(targetDir = process.cwd()) {
  let availableRam = freemem()
  let swapUsed = null
  if (platform() === 'linux') {
    const info = readProcMeminfo()
    if (info) {
      if (typeof info.MemAvailable === 'number') availableRam = info.MemAvailable
      if (typeof info.SwapTotal === 'number' && typeof info.SwapFree === 'number') {
        swapUsed = Math.max(0, info.SwapTotal - info.SwapFree)
      }
    }
  } else if (platform() === 'darwin') {
    const mac = readMacMemoryStats()
    if (mac.availableRam !== null) availableRam = mac.availableRam
    if (mac.swapUsed !== null) swapUsed = mac.swapUsed
  }
  let diskFree = null
  try {
    const probeDir = existsSync(targetDir) ? targetDir : dirname(resolve(targetDir))
    if (typeof statfsSync === 'function' && existsSync(probeDir)) {
      const sf = statfsSync(probeDir)
      diskFree = Number(sf.bavail) * Number(sf.bsize)
    }
  } catch {}
  return {
    timestamp_utc: new Date().toISOString(),
    loadavg: loadavg(),
    cpu_count: cpus().length,
    total_mem_bytes: totalmem(),
    available_ram_bytes: availableRam,
    swap_used_bytes: swapUsed,
    disk_free_bytes: diskFree,
  }
}

function normalizeExcludePrefixes(repoRoot, excludePaths) {
  const rootAbs = resolve(repoRoot)
  const prefixes = []
  for (const p of excludePaths ?? []) {
    if (!isNonEmptyString(p)) continue
    const abs = isAbsolute(p) ? resolve(p) : resolve(rootAbs, p)
    const rel = relative(rootAbs, abs).replaceAll('\\', '/')
    if (!rel || rel === '.' || rel.startsWith('..') || isAbsolute(rel)) continue
    prefixes.push(rel.replace(/\/+$/, ''))
  }
  return prefixes
}

function isExcludedRelPath(relPath, prefixes) {
  for (const prefix of prefixes) {
    if (relPath === prefix || relPath.startsWith(`${prefix}/`)) return true
  }
  return false
}

function parsePorcelainZ(buf) {
  const entries = []
  let i = 0
  while (i < buf.length) {
    const nul = buf.indexOf(0, i)
    if (nul === -1) break
    const rec = buf.subarray(i, nul)
    i = nul + 1
    if (rec.length < 4) continue
    const xy = rec.subarray(0, 2).toString('utf8')
    const path = rec.subarray(3).toString('utf8')
    let origPath = null
    if (xy[0] === 'R' || xy[0] === 'C' || xy[1] === 'R' || xy[1] === 'C') {
      const nul2 = buf.indexOf(0, i)
      if (nul2 !== -1) {
        origPath = buf.subarray(i, nul2).toString('utf8')
        i = nul2 + 1
      }
    }
    entries.push({ xy, path, origPath })
  }
  return entries
}

function loadIndexBlobMap(repoRoot) {
  const ls = spawnSync('git', ['ls-files', '-s', '-z'], {
    cwd: repoRoot,
    encoding: 'buffer',
    maxBuffer: 64 * 1024 * 1024,
  })
  if (ls.error || ls.status !== 0 || !ls.stdout) {
    return { ok: false, reason: `git ls-files failed: ${ls.error?.message ?? ls.stderr?.toString('utf8').trim() ?? `exit ${ls.status}`}` }
  }
  const map = new Map()
  const buf = ls.stdout
  let i = 0
  while (i < buf.length) {
    const nul = buf.indexOf(0, i)
    if (nul === -1) break
    const rec = buf.subarray(i, nul).toString('utf8')
    i = nul + 1
    const tab = rec.indexOf('\t')
    if (tab === -1) continue
    const meta = rec.slice(0, tab)
    const p = rec.slice(tab + 1)
    const prev = map.get(p)
    map.set(p, prev ? `${prev}|${meta}` : meta)
  }
  return { ok: true, map }
}

// Deterministic, streaming source identity (R22-05).
// Captures HEAD, staged changes (index blob hashes), unstaged modifications,
// untracked file contents, deletions, and binary files without loading large
// files into memory. Never misclassifies git failures as a clean working tree.
export function collectSourceIdentity(repoRoot, { excludePaths = [] } = {}) {
  const rev = spawnSync('git', ['rev-parse', 'HEAD'], { cwd: repoRoot, encoding: 'utf8' })
  if (rev.error || rev.status !== 0) {
    const detail = rev.error?.message ?? (rev.stderr || '').trim() ?? `exit ${rev.status}`
    return {
      git_commit: null,
      dirty: true,
      dirty_fingerprint_sha256: null,
      reusable: false,
      reason: `git rev-parse HEAD failed: ${detail}`,
    }
  }
  const gitCommit = rev.stdout.trim()
  if (!GIT_SHA_RE.test(gitCommit)) {
    return {
      git_commit: null,
      dirty: true,
      dirty_fingerprint_sha256: null,
      reusable: false,
      reason: `invalid git commit SHA from git rev-parse HEAD: '${gitCommit}'`,
    }
  }

  const st = spawnSync('git', ['status', '--porcelain=v1', '-z', '-uall'], {
    cwd: repoRoot,
    encoding: 'buffer',
    maxBuffer: 64 * 1024 * 1024,
  })
  if (st.error || st.status !== 0 || !st.stdout) {
    const detail = st.error?.message ?? st.stderr?.toString('utf8').trim() ?? `exit ${st.status}`
    return {
      git_commit: gitCommit,
      dirty: true,
      dirty_fingerprint_sha256: null,
      reusable: false,
      reason: `git status failed: ${detail}`,
    }
  }

  const excludePrefixes = normalizeExcludePrefixes(repoRoot, excludePaths)
  const rawEntries = parsePorcelainZ(st.stdout)
  const entries = rawEntries.filter((e) => !isExcludedRelPath(e.path, excludePrefixes))

  if (entries.length === 0) {
    return {
      git_commit: gitCommit,
      dirty: false,
      dirty_fingerprint_sha256: null,
      reusable: true,
      reason: null,
    }
  }

  const indexRes = loadIndexBlobMap(repoRoot)
  if (!indexRes.ok) {
    return {
      git_commit: gitCommit,
      dirty: true,
      dirty_fingerprint_sha256: null,
      reusable: false,
      reason: indexRes.reason,
    }
  }

  entries.sort((a, b) => cmpCodeUnit(a.path, b.path) || cmpCodeUnit(a.xy, b.xy) || cmpCodeUnit(a.origPath ?? '', b.origPath ?? ''))

  const hasher = createHash('sha256')
  hasher.update('unwasm-source-dirty-v2\0')
  for (const e of entries) {
    hasher.update(e.xy)
    hasher.update('\0')
    hasher.update(e.path)
    hasher.update('\0')
    if (e.origPath !== null) {
      hasher.update(e.origPath)
    }
    hasher.update('\0')
    const idxMeta = indexRes.map.get(e.path) ?? 'NONE'
    hasher.update(`IDX:${idxMeta}\0`)

    const full = join(repoRoot, e.path)
    let lst = null
    try {
      lst = lstatSync(full)
    } catch {
      lst = null
    }
    if (!lst) {
      hasher.update('WT:MISSING\0')
    } else if (lst.isSymbolicLink()) {
      hasher.update(`WT:SYMLINK:${readlinkSync(full)}\0`)
    } else if (lst.isFile()) {
      hasher.update(`WT:FILE:${lst.size}:${sha256File(full)}\0`)
    } else if (lst.isDirectory()) {
      hasher.update('WT:DIR\0')
    } else {
      hasher.update('WT:OTHER\0')
    }
  }

  return {
    git_commit: gitCommit,
    dirty: true,
    dirty_fingerprint_sha256: hasher.digest('hex'),
    reusable: true,
    reason: null,
  }
}

export function walkStageFiles(dir, { stage = null, excludeDirs = null, pred = null } = {}) {
  const contract = stage ? getStageContract(stage) : null
  const effExclude = excludeDirs ?? (contract ? contract.excludeDirs : ['_build', 'node_modules', '.git'])
  const effPred = pred ?? (contract ? contract.pred : null)

  const out = []
  if (!existsSync(dir)) return out
  const exclude = new Set(effExclude)
  const stack = [dir]
  while (stack.length > 0) {
    const cur = stack.pop()
    for (const ent of readdirSync(cur, { withFileTypes: true })) {
      const full = join(cur, ent.name)
      if (ent.isDirectory()) {
        if (exclude.has(ent.name)) continue
        stack.push(full)
      } else if (ent.isFile()) {
        const rel = relative(dir, full).replaceAll('\\', '/')
        if (!effPred || effPred(full, ent.name, rel)) out.push({ full, rel })
      }
    }
  }
  out.sort((a, b) => cmpCodeUnit(a.rel, b.rel))
  return out.map((e) => e.full)
}

export function hashDirectoryTree(
  dir,
  { stage = null, excludeDirs = null, pred = null, requiredFiles = null } = {},
) {
  const contract = stage ? getStageContract(stage) : null
  const files = walkStageFiles(dir, { stage, excludeDirs, pred })
  let totalBytes = 0
  const lines = []
  const fileHashes = {}
  for (const full of files) {
    const rel = relative(dir, full).replaceAll('\\', '/')
    const st = statSync(full)
    const hash = sha256File(full)
    totalBytes += st.size
    lines.push(`${rel}\0${st.size}\0${hash}\n`)
    fileHashes[rel] = hash
  }

  const reqSet = new Set(contract ? contract.requiredFiles : [])
  for (const r of requiredFiles ?? []) reqSet.add(r)
  const sortedReqs = [...reqSet].sort(cmpCodeUnit)

  const required = {}
  for (const req of sortedReqs) {
    const norm = req.replaceAll('\\', '/')
    if (!isSafeRelPath(norm)) {
      throw new Error(`unsafe required file path '${req}'${stage ? ` for stage '${stage}'` : ''}`)
    }
    if (fileHashes[norm] !== undefined) {
      required[norm] = fileHashes[norm]
    } else {
      const full = join(dir, norm)
      if (!existsSync(full) || !statSync(full).isFile()) {
        throw new Error(`missing required artifact '${norm}'${stage ? ` in stage '${stage}'` : ''} (${full})`)
      }
      required[norm] = sha256File(full)
    }
  }

  return {
    file_count: files.length,
    total_bytes: totalBytes,
    tree_sha256: sha256Hex(lines.join('')),
    required_files: required,
  }
}

export function validateManifestStructure(m, stage) {
  let contract
  try {
    contract = getStageContract(stage)
  } catch (err) {
    return { ok: false, reason: err.message }
  }
  if (!isPlainObject(m)) {
    return { ok: false, reason: `invalid manifest root for stage '${stage}': expected object` }
  }
  if (m.schema !== MANIFEST_SCHEMA) {
    return { ok: false, reason: `manifest schema mismatch: got ${m.schema}, expected ${MANIFEST_SCHEMA}` }
  }
  if (m.stage !== stage) {
    return { ok: false, reason: `manifest stage mismatch: got ${m.stage}, expected ${stage}` }
  }
  if (m.status !== 'complete') {
    return { ok: false, reason: `incomplete stage build: status=${m.status}` }
  }

  // source
  if (!isPlainObject(m.source)) {
    return { ok: false, reason: `missing or invalid manifest field 'source'` }
  }
  if (m.source.reusable === false) {
    return { ok: false, reason: `source identity is not reusable: ${m.source.reason ?? 'unknown reason'}` }
  }
  if (m.source.reusable !== true) {
    return { ok: false, reason: `missing or invalid manifest field 'source.reusable' (expected true)` }
  }
  if (!isNonEmptyString(m.source.git_commit)) {
    return { ok: false, reason: `missing or invalid manifest field 'source.git_commit'` }
  }
  if (typeof m.source.dirty !== 'boolean') {
    return { ok: false, reason: `missing or invalid manifest field 'source.dirty'` }
  }
  if (m.source.dirty) {
    if (!isSha256(m.source.dirty_fingerprint_sha256)) {
      return { ok: false, reason: `missing or invalid manifest field 'source.dirty_fingerprint_sha256' for dirty tree` }
    }
  } else if (m.source.dirty_fingerprint_sha256 !== null) {
    return { ok: false, reason: `invalid manifest field 'source.dirty_fingerprint_sha256' (expected null for clean tree)` }
  }

  // input
  if (!isPlainObject(m.input)) {
    return { ok: false, reason: `missing or invalid manifest field 'input'` }
  }
  if (!isNonEmptyString(m.input.fixture_name)) {
    return { ok: false, reason: `missing or invalid manifest field 'input.fixture_name'` }
  }
  if (!isNonEmptyString(m.input.fixture_version)) {
    return { ok: false, reason: `missing or invalid manifest field 'input.fixture_version'` }
  }
  if (!isSha256(m.input.wasm_sha256)) {
    return { ok: false, reason: `missing or invalid manifest field 'input.wasm_sha256'` }
  }
  if (!Number.isInteger(m.input.wasm_bytes) || m.input.wasm_bytes < 0) {
    return { ok: false, reason: `missing or invalid manifest field 'input.wasm_bytes'` }
  }

  // compiler
  if (!isPlainObject(m.compiler)) {
    return { ok: false, reason: `missing or invalid manifest field 'compiler'` }
  }
  for (const k of ['binary_path', 'moon_version', 'moonc_version', 'target', 'build_profile']) {
    if (!isNonEmptyString(m.compiler[k])) {
      return { ok: false, reason: `missing or invalid manifest field 'compiler.${k}'` }
    }
  }
  if (!isSha256(m.compiler.binary_sha256)) {
    return { ok: false, reason: `missing or invalid manifest field 'compiler.binary_sha256'` }
  }

  // config
  if (!isPlainObject(m.config)) {
    return { ok: false, reason: `missing or invalid manifest field 'config'` }
  }
  if (!isNonEmptyString(m.config.ssa_simplify)) {
    return { ok: false, reason: `missing or invalid manifest field 'config.ssa_simplify'` }
  }
  for (const k of ['demand_i64', 'minify', 'bundle', 'lazy']) {
    if (typeof m.config[k] !== 'boolean') {
      return { ok: false, reason: `missing or invalid manifest field 'config.${k}'` }
    }
  }
  for (const k of ['build_flags', 'split_flags']) {
    if (!isStringArray(m.config[k])) {
      return { ok: false, reason: `missing or invalid manifest field 'config.${k}'` }
    }
  }

  // dependencies
  if (!isPlainObject(m.dependencies)) {
    return { ok: false, reason: `missing or invalid manifest field 'dependencies'` }
  }
  if (contract.requiresUpstream) {
    if (!isSha256(m.dependencies.upstream_manifest_sha256)) {
      return { ok: false, reason: `missing or invalid manifest field 'dependencies.upstream_manifest_sha256' for stage '${stage}'` }
    }
  } else if (m.dependencies.upstream_manifest_sha256 !== null) {
    return { ok: false, reason: `invalid manifest field 'dependencies.upstream_manifest_sha256' for stage '${stage}' (expected null)` }
  }

  // artifacts
  if (!isPlainObject(m.artifacts)) {
    return { ok: false, reason: `missing or invalid manifest field 'artifacts'` }
  }
  if (!isNonEmptyString(m.artifacts.root)) {
    return { ok: false, reason: `missing or invalid manifest field 'artifacts.root'` }
  }
  if (!Number.isInteger(m.artifacts.file_count) || m.artifacts.file_count < 0) {
    return { ok: false, reason: `missing or invalid manifest field 'artifacts.file_count'` }
  }
  if (!Number.isInteger(m.artifacts.total_bytes) || m.artifacts.total_bytes < 0) {
    return { ok: false, reason: `missing or invalid manifest field 'artifacts.total_bytes'` }
  }
  if (!isSha256(m.artifacts.tree_sha256)) {
    return { ok: false, reason: `missing or invalid manifest field 'artifacts.tree_sha256'` }
  }
  if (!isPlainObject(m.artifacts.required_files)) {
    return { ok: false, reason: `missing or invalid manifest field 'artifacts.required_files'` }
  }
  const reqEntries = Object.entries(m.artifacts.required_files)
  if (reqEntries.length === 0) {
    return { ok: false, reason: `partial build: manifest records zero required_files for stage '${stage}'` }
  }
  for (const [rel, hash] of reqEntries) {
    if (!isSafeRelPath(rel)) {
      return { ok: false, reason: `invalid path '${rel}' in manifest 'artifacts.required_files'` }
    }
    if (!isSha256(hash)) {
      return { ok: false, reason: `invalid sha256 hash for '${rel}' in manifest 'artifacts.required_files'` }
    }
  }
  for (const mustRel of contract.requiredFiles) {
    if (m.artifacts.required_files[mustRel] === undefined) {
      return { ok: false, reason: `incomplete manifest: missing contract required file '${mustRel}' for stage '${stage}'` }
    }
  }

  return { ok: true }
}

export function stageManifestPath(workDir, stage) {
  return join(workDir, 'manifests', `${stage}.manifest.json`)
}

export function writeStageManifest(workDir, stage, manifest) {
  getStageContract(stage)
  const record = {
    schema: MANIFEST_SCHEMA,
    stage,
    ...manifest,
  }
  if (record.status === 'complete') {
    const check = validateManifestStructure(record, stage)
    if (!check.ok) {
      throw new Error(`refusing to write incomplete '${stage}' manifest: ${check.reason}`)
    }
  }
  const p = stageManifestPath(workDir, stage)
  mkdirSync(dirname(p), { recursive: true })
  const payload = JSON.stringify(record, null, 2) + '\n'
  const tmp = `${p}.tmp.${process.pid}.${randomUUID()}`
  writeFileSync(tmp, payload, 'utf8')
  renameSync(tmp, p)
  return { path: p, sha256: sha256Hex(payload) }
}

export function readStageManifest(workDir, stage) {
  const p = stageManifestPath(workDir, stage)
  if (!existsSync(p)) return null
  const raw = readFileSync(p, 'utf8')
  const data = JSON.parse(raw)
  return { path: p, data, sha256: sha256Hex(raw) }
}

function stableJson(v) {
  return JSON.stringify(v ?? null)
}

export function resolveReusedTiming(manifest, stderrPath) {
  const t = manifest?.timing
  if (!t || !t.source_log_sha256 || !stderrPath || !existsSync(stderrPath)) {
    return {
      status: 'missing_or_stale',
      wall_ms: null,
      user_ms: null,
      sys_ms: null,
      max_rss_bytes: null,
    }
  }
  const actualHash = sha256File(stderrPath)
  if (actualHash !== t.source_log_sha256) {
    return {
      status: 'missing_or_stale',
      wall_ms: null,
      user_ms: null,
      sys_ms: null,
      max_rss_bytes: null,
      reason: 'stderr log hash mismatch',
    }
  }
  return {
    status: 'reused',
    wall_ms: t.wall_ms ?? null,
    user_ms: t.user_ms ?? null,
    sys_ms: t.sys_ms ?? null,
    max_rss_bytes: t.max_rss_bytes ?? null,
    source_log_sha256: t.source_log_sha256,
  }
}

// Validate that an existing stage output can be safely reused for `expected`.
// Uses the exact same STAGE_CONTRACTS[stage] predicate and requiredFiles as
// manifest generation. Returns { ok: true, manifest, manifest_sha256, timing }
// or { ok: false, reason }.
export function validateStageReuse(
  workDir,
  stage,
  expected,
  {
    stageDir,
    stderrPath = null,
  } = {},
) {
  let contract
  try {
    contract = getStageContract(stage)
  } catch (err) {
    return { ok: false, reason: err.message }
  }

  if (!isPlainObject(expected)) {
    return { ok: false, reason: `invalid expected identity object for stage '${stage}'` }
  }
  if (expected.source?.reusable === false) {
    return { ok: false, reason: `current source identity is not reusable: ${expected.source.reason ?? 'git unavailable'}` }
  }

  const mPath = stageManifestPath(workDir, stage)
  if (!existsSync(mPath)) {
    return { ok: false, reason: `missing manifest for stage '${stage}' (${mPath})` }
  }
  let raw
  let m
  try {
    raw = readFileSync(mPath, 'utf8')
    m = JSON.parse(raw)
  } catch (err) {
    return { ok: false, reason: `corrupt manifest JSON for stage '${stage}': ${err.message}` }
  }

  const structCheck = validateManifestStructure(m, stage)
  if (!structCheck.ok) {
    return structCheck
  }

  const checks = [
    ['source.git_commit', m.source.git_commit, expected.source?.git_commit],
    ['source.dirty', m.source.dirty, expected.source?.dirty],
    ['source.dirty_fingerprint_sha256', m.source.dirty_fingerprint_sha256, expected.source?.dirty_fingerprint_sha256],
    ['input.fixture_name', m.input.fixture_name, expected.input?.fixture_name],
    ['input.fixture_version', m.input.fixture_version, expected.input?.fixture_version],
    ['input.wasm_sha256', m.input.wasm_sha256, expected.input?.wasm_sha256],
    ['input.wasm_bytes', m.input.wasm_bytes, expected.input?.wasm_bytes],
    ['compiler.binary_path', m.compiler.binary_path, expected.compiler?.binary_path],
    ['compiler.binary_sha256', m.compiler.binary_sha256, expected.compiler?.binary_sha256],
    ['compiler.moon_version', m.compiler.moon_version, expected.compiler?.moon_version],
    ['compiler.moonc_version', m.compiler.moonc_version, expected.compiler?.moonc_version],
    ['compiler.target', m.compiler.target, expected.compiler?.target],
    ['compiler.build_profile', m.compiler.build_profile, expected.compiler?.build_profile],
    ['config.ssa_simplify', m.config.ssa_simplify, expected.config?.ssa_simplify],
    ['config.demand_i64', m.config.demand_i64, expected.config?.demand_i64],
    ['config.build_flags', stableJson(m.config.build_flags), stableJson(expected.config?.build_flags)],
    ['config.split_flags', stableJson(m.config.split_flags), stableJson(expected.config?.split_flags)],
    ['config.minify', m.config.minify, expected.config?.minify],
    ['config.bundle', m.config.bundle, expected.config?.bundle],
    ['config.lazy', m.config.lazy, expected.config?.lazy],
    [
      'dependencies.upstream_manifest_sha256',
      m.dependencies.upstream_manifest_sha256,
      expected.dependencies?.upstream_manifest_sha256,
    ],
  ]
  for (const [field, actual, exp] of checks) {
    if (exp === undefined) {
      return { ok: false, reason: `missing expected identity field '${field}' for stage '${stage}'` }
    }
    if (actual !== exp) {
      return { ok: false, reason: `config/identity mismatch on ${field}: manifest=${actual} expected=${exp}` }
    }
  }

  if (!stageDir || !existsSync(stageDir)) {
    return { ok: false, reason: `stage directory missing: ${stageDir}` }
  }

  const reqKeys = new Set([...contract.requiredFiles, ...Object.keys(m.artifacts.required_files)])
  for (const rel of reqKeys) {
    const expectedHash = m.artifacts.required_files[rel]
    if (!isSha256(expectedHash)) {
      return { ok: false, reason: `missing expected hash for required artifact '${rel}' in stage '${stage}'` }
    }
    const full = join(stageDir, rel)
    if (!existsSync(full) || !statSync(full).isFile()) {
      return { ok: false, reason: `missing required artifact '${rel}' in stage '${stage}'` }
    }
    const actualHash = sha256File(full)
    if (actualHash !== expectedHash) {
      return { ok: false, reason: `corrupt artifact hash mismatch for '${rel}': got ${actualHash}, expected ${expectedHash}` }
    }
  }

  if (stage === 'split-esm') {
    const indexPath = join(stageDir, 'index.mjs')
    const indexText = readFileSync(indexPath, 'utf8')
    const chunkRefs = new Set()
    for (const match of indexText.matchAll(/['"]\.\/(chunk_[^'"]+\.mjs)['"]/g)) {
      chunkRefs.add(match[1])
    }
    for (const chunkFile of chunkRefs) {
      const fullChunk = join(stageDir, chunkFile)
      if (!existsSync(fullChunk) || !statSync(fullChunk).isFile()) {
        return { ok: false, reason: `missing referenced chunk '${chunkFile}' (index.mjs-only partial split)` }
      }
    }
  }

  let current
  try {
    current = hashDirectoryTree(stageDir, { stage })
  } catch (err) {
    return { ok: false, reason: `failed to hash stage '${stage}' directory: ${err.message}` }
  }

  if (current.tree_sha256 !== m.artifacts.tree_sha256) {
    return {
      ok: false,
      reason: `artifact tree hash mismatch (corrupt or modified files): got ${current.tree_sha256}, expected ${m.artifacts.tree_sha256}`,
    }
  }
  if (current.file_count !== m.artifacts.file_count) {
    return {
      ok: false,
      reason: `artifact file_count mismatch: got ${current.file_count}, expected ${m.artifacts.file_count}`,
    }
  }
  if (current.total_bytes !== m.artifacts.total_bytes) {
    return {
      ok: false,
      reason: `artifact total_bytes mismatch: got ${current.total_bytes}, expected ${m.artifacts.total_bytes}`,
    }
  }

  return {
    ok: true,
    manifest: m,
    manifest_sha256: sha256Hex(raw),
    timing: resolveReusedTiming(m, stderrPath),
  }
}

function defaultIsPidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false
  try {
    process.kill(pid, 0)
    return true
  } catch (err) {
    if (err?.code === 'EPERM') return true
    return false
  }
}

function readLockJson(lockPath) {
  try {
    const raw = readFileSync(lockPath, 'utf8')
    const parsed = JSON.parse(raw)
    if (!isPlainObject(parsed)) return { ok: false, raw, data: null }
    return { ok: true, raw, data: parsed }
  } catch (err) {
    return { ok: false, err, data: null }
  }
}

function sameLockIdentity(a, b) {
  if (!a || !b) return false
  if (isNonEmptyString(a.token) || isNonEmptyString(b.token)) {
    return a.token === b.token
  }
  return a.pid === b.pid && a.hostname === b.hostname && a.started_at_utc === b.started_at_utc
}

// Race-free exclusive benchmark lock with unique ownership token and atomic
// creation (temp file + POSIX linkSync) plus serialized stale-lock recovery (R22-06).
export function acquireBenchLock(
  workDir,
  { owner = 'unwasm-bench', command = process.argv.join(' '), verifyPidAlive = defaultIsPidAlive, host = hostname() } = {},
) {
  mkdirSync(workDir, { recursive: true })
  const lockPath = join(workDir, LOCK_FILENAME)
  const recoverPath = `${lockPath}.recover`
  const token = randomUUID()
  const record = {
    schema: 'unwasm-bench-lock-v2',
    token,
    owner,
    pid: process.pid,
    started_at_utc: new Date().toISOString(),
    hostname: host,
    work_dir: resolve(workDir),
    command,
  }
  const payload = JSON.stringify(record, null, 2) + '\n'

  const tryAtomicCreate = () => {
    const tmpPath = `${lockPath}.tmp.${process.pid}.${token}`
    const fd = openSync(tmpPath, 'wx', 0o644)
    try {
      writeSync(fd, payload, 0, 'utf8')
    } finally {
      closeSync(fd)
    }
    try {
      linkSync(tmpPath, lockPath)
    } finally {
      try {
        unlinkSync(tmpPath)
      } catch {}
    }
  }

  let recoveredStale = null
  try {
    tryAtomicCreate()
  } catch (err) {
    if (err?.code !== 'EEXIST') throw err

    const observed = readLockJson(lockPath)
    if (!observed.ok || !Number.isInteger(observed.data.pid) || !isNonEmptyString(observed.data.hostname)) {
      throw new Error(
        `corrupt or unreadable benchmark lock at ${lockPath}; refusing auto-removal. ` +
          `Verify no benchmark is running and manually remove it with: rm -f "${lockPath}"`,
      )
    }
    const existing = observed.data
    if (existing.hostname !== host) {
      throw new Error(
        `benchmark lock at ${lockPath} belongs to another host (${existing.hostname}, pid=${existing.pid}, owner=${existing.owner}); ` +
          `refusing auto-removal. Verify the remote run has finished and manually remove it with: rm -f "${lockPath}"`,
      )
    }
    if (verifyPidAlive(existing.pid)) {
      throw new Error(
        `concurrent benchmark invocation blocked by ${lockPath} ` +
          `(owner=${existing.owner} pid=${existing.pid} host=${existing.hostname} started=${existing.started_at_utc} token=${existing.token ?? 'legacy'})`,
      )
    }

    // Serialize stale-lock recovery so two racing processes can never unlink a
    // freshly acquired live lock.
    let recoverFd = null
    try {
      recoverFd = openSync(recoverPath, 'wx', 0o644)
      writeSync(recoverFd, JSON.stringify({ pid: process.pid, token, started_at_utc: new Date().toISOString() }) + '\n', 0, 'utf8')
      closeSync(recoverFd)
      recoverFd = null
    } catch (recErr) {
      if (recErr?.code === 'EEXIST') {
        let staleRecoverHint = ''
        try {
          const st = statSync(recoverPath)
          if (Date.now() - st.mtimeMs > RECOVER_LOCK_STALE_MS) {
            staleRecoverHint = ` If stuck, inspect and remove "${recoverPath}".`
          }
        } catch {}
        throw new Error(`concurrent stale-lock recovery in progress for ${lockPath}.${staleRecoverHint}`)
      }
      throw recErr
    }

    try {
      const recheck = readLockJson(lockPath)
      if (!recheck.ok) {
        if (!existsSync(lockPath)) {
          // Another process already removed it; try atomic create now.
          tryAtomicCreate()
        } else {
          throw new Error(
            `corrupt benchmark lock at ${lockPath} during recovery; manually inspect and remove with: rm -f "${lockPath}"`,
          )
        }
      } else {
        const cur = recheck.data
        if (!sameLockIdentity(existing, cur)) {
          throw new Error(
            `concurrent benchmark invocation acquired ${lockPath} during stale recovery ` +
              `(owner=${cur.owner} pid=${cur.pid} token=${cur.token ?? 'legacy'})`,
          )
        }
        if (cur.hostname !== host || verifyPidAlive(cur.pid)) {
          throw new Error(
            `benchmark lock at ${lockPath} is active (owner=${cur.owner} pid=${cur.pid} host=${cur.hostname})`,
          )
        }
        unlinkSync(lockPath)
        recoveredStale = {
          pid: cur.pid,
          owner: cur.owner,
          started_at_utc: cur.started_at_utc,
          token: cur.token ?? null,
        }
        tryAtomicCreate()
      }
    } finally {
      try {
        if (recoverFd !== null) closeSync(recoverFd)
      } catch {}
      try {
        unlinkSync(recoverPath)
      } catch {}
    }
  }

  let released = false
  const release = () => {
    if (released) return
    released = true
    try {
      if (existsSync(lockPath)) {
        const cur = readLockJson(lockPath)
        if (cur.ok && cur.data.token === token && cur.data.pid === process.pid) {
          unlinkSync(lockPath)
        }
      }
    } catch {}
  }

  return { lockPath, token, recoveredStale, release }
}

// Scan generatedDir/chunk_*/funcs*.mbt to build a reverse map from generated
// chunk/function names to original Wasm function indices & names.
export function buildFuncReverseMap(generatedDir) {
  const byKey = {}
  const files = walkStageFiles(generatedDir, {
    pred: (full) => /\/chunk_[^/]+\/funcs[^/]*\.mbt$/.test(full.replaceAll('\\', '/')),
  })
  for (const full of files) {
    const rel = relative(generatedDir, full).replaceAll('\\', '/')
    const chunkMatch = rel.match(/^(chunk_[^/]+)\//)
    const chunk = chunkMatch ? chunkMatch[1] : 'unknown'
    const text = readFileSync(full, 'utf8')
    const lines = text.split('\n')
    let pendingWasm = null
    for (const line of lines) {
      const cm = line.match(/^\/\/\s*wasm func #(\d+):?\s*(.*)$/)
      if (cm) {
        pendingWasm = { wasm_func_index: Number(cm[1]), wasm_name: cm[2].trim() || null }
        continue
      }
      const fm = line.match(/^pub fn (f_\d+)\(/)
      if (fm && pendingWasm) {
        const fnName = fm[1]
        byKey[`${chunk}::${fnName}`] = {
          chunk,
          fn_name: fnName,
          wasm_func_index: pendingWasm.wasm_func_index,
          wasm_name: pendingWasm.wasm_name,
        }
        pendingWasm = null
      }
    }
  }
  return byKey
}

export function lookupGeneratedFunc(funcMap, { functionName = '', url = '' } = {}) {
  if (!funcMap) return null
  const fn = String(functionName ?? '')
  const u = String(url ?? '')
  // Mangled MoonBit JS symbol: e.g. _M0FP34test7hashmix10chunk__0004f__0
  const mangled = fn.match(/(chunk_+\d+).*?(f_+\d+)/)
  if (mangled) {
    const chunk = mangled[1].replace(/__+/g, '_')
    const name = mangled[2].replace(/__+/g, '_')
    return funcMap[`${chunk}::${name}`] ?? null
  }
  // Unmangled or URL-qualified: functionName="f_12", url=".../chunk_000.mjs"
  const simpleFn = fn.match(/^(f_\d+)$/)
  const urlChunk = u.match(/(chunk_\d+)\.mjs/)
  if (simpleFn && urlChunk) {
    return funcMap[`${urlChunk[1]}::${simpleFn[1]}`] ?? null
  }
  return null
}
