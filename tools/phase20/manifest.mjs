// Stage manifest, cache integrity validation, benchmark exclusion lock,
// system telemetry, and generated-function reverse-mapping helpers for
// Phase 21 benchmark reproducibility.
import { spawnSync } from 'node:child_process'
import {
  closeSync,
  existsSync,
  mkdirSync,
  openSync,
  readdirSync,
  readFileSync,
  renameSync,
  rmSync,
  statfsSync,
  statSync,
  unlinkSync,
  writeFileSync,
  writeSync,
} from 'node:fs'
import { cpus, freemem, hostname, loadavg, platform, totalmem } from 'node:os'
import { dirname, join, relative, resolve } from 'node:path'
import { sha256File, sha256Hex } from './lib.mjs'

export const MANIFEST_SCHEMA = 'unwasm-phase21-stage-manifest-v1'
export const LOCK_FILENAME = '.bench.lock'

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

export function collectSourceIdentity(repoRoot) {
  const rev = spawnSync('git', ['rev-parse', 'HEAD'], { cwd: repoRoot, encoding: 'utf8' })
  const gitCommit = rev.status === 0 ? rev.stdout.trim() : 'unknown'
  const st = spawnSync('git', ['status', '--porcelain'], { cwd: repoRoot, encoding: 'utf8' })
  const statusText = st.status === 0 ? st.stdout : ''
  const dirty = statusText.trim().length > 0
  let dirtyFingerprint = null
  if (dirty) {
    const diff = spawnSync('git', ['diff', 'HEAD'], {
      cwd: repoRoot,
      encoding: 'buffer',
      maxBuffer: 64 * 1024 * 1024,
    })
    const sortedStatus = statusText
      .split('\n')
      .filter(Boolean)
      .sort()
      .join('\n')
    const diffBuf = diff.status === 0 && diff.stdout ? diff.stdout : Buffer.alloc(0)
    dirtyFingerprint = sha256Hex(Buffer.concat([Buffer.from(sortedStatus + '\n'), diffBuf]))
  }
  return {
    git_commit: gitCommit,
    dirty,
    dirty_fingerprint_sha256: dirtyFingerprint,
  }
}

export function walkStageFiles(dir, { excludeDirs = ['_build', 'node_modules', '.git'], pred = null } = {}) {
  const out = []
  if (!existsSync(dir)) return out
  const exclude = new Set(excludeDirs)
  const stack = [dir]
  while (stack.length > 0) {
    const cur = stack.pop()
    for (const ent of readdirSync(cur, { withFileTypes: true })) {
      const full = join(cur, ent.name)
      if (ent.isDirectory()) {
        if (exclude.has(ent.name)) continue
        stack.push(full)
      } else if (ent.isFile()) {
        if (!pred || pred(full, ent.name)) out.push(full)
      }
    }
  }
  out.sort((a, b) => relative(dir, a).localeCompare(relative(dir, b)))
  return out
}

export function hashDirectoryTree(dir, { excludeDirs = ['_build', 'node_modules', '.git'], pred = null, requiredFiles = [] } = {}) {
  const files = walkStageFiles(dir, { excludeDirs, pred })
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
  const required = {}
  for (const req of requiredFiles) {
    const norm = req.replaceAll('\\', '/')
    if (fileHashes[norm] !== undefined) {
      required[norm] = fileHashes[norm]
    } else {
      const full = join(dir, norm)
      if (existsSync(full) && statSync(full).isFile()) {
        required[norm] = sha256File(full)
      }
    }
  }
  return {
    file_count: files.length,
    total_bytes: totalBytes,
    tree_sha256: sha256Hex(lines.join('')),
    required_files: required,
  }
}

export function stageManifestPath(workDir, stage) {
  return join(workDir, 'manifests', `${stage}.manifest.json`)
}

export function writeStageManifest(workDir, stage, manifest) {
  const p = stageManifestPath(workDir, stage)
  mkdirSync(dirname(p), { recursive: true })
  const payload = JSON.stringify(
    {
      schema: MANIFEST_SCHEMA,
      stage,
      ...manifest,
    },
    null,
    2,
  ) + '\n'
  const tmp = `${p}.tmp.${process.pid}.${Date.now()}`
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
// Returns { ok: true, manifest, manifest_sha256, timing } or { ok: false, reason }.
export function validateStageReuse(
  workDir,
  stage,
  expected,
  {
    stageDir,
    excludeDirs = ['_build', 'node_modules', '.git'],
    pred = null,
    stderrPath = null,
  } = {},
) {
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
  if (m.schema !== MANIFEST_SCHEMA) {
    return { ok: false, reason: `manifest schema mismatch: got ${m.schema}, expected ${MANIFEST_SCHEMA}` }
  }
  if (m.stage !== stage) {
    return { ok: false, reason: `manifest stage mismatch: got ${m.stage}, expected ${stage}` }
  }
  if (m.status !== 'complete') {
    return { ok: false, reason: `incomplete stage build: status=${m.status}` }
  }

  const checks = [
    ['source.git_commit', m.source?.git_commit, expected.source?.git_commit],
    ['source.dirty', m.source?.dirty, expected.source?.dirty],
    ['source.dirty_fingerprint_sha256', m.source?.dirty_fingerprint_sha256, expected.source?.dirty_fingerprint_sha256],
    ['input.fixture_name', m.input?.fixture_name, expected.input?.fixture_name],
    ['input.fixture_version', m.input?.fixture_version, expected.input?.fixture_version],
    ['input.wasm_sha256', m.input?.wasm_sha256, expected.input?.wasm_sha256],
    ['compiler.binary_sha256', m.compiler?.binary_sha256, expected.compiler?.binary_sha256],
    ['compiler.moon_version', m.compiler?.moon_version, expected.compiler?.moon_version],
    ['compiler.moonc_version', m.compiler?.moonc_version, expected.compiler?.moonc_version],
    ['compiler.target', m.compiler?.target, expected.compiler?.target],
    ['compiler.build_profile', m.compiler?.build_profile, expected.compiler?.build_profile],
    ['config.ssa_simplify', m.config?.ssa_simplify, expected.config?.ssa_simplify],
    ['config.demand_i64', m.config?.demand_i64, expected.config?.demand_i64],
    ['config.build_flags', stableJson(m.config?.build_flags), stableJson(expected.config?.build_flags)],
    ['config.split_flags', stableJson(m.config?.split_flags), stableJson(expected.config?.split_flags)],
    ['config.minify', m.config?.minify, expected.config?.minify],
    ['config.bundle', m.config?.bundle, expected.config?.bundle],
    ['config.lazy', m.config?.lazy, expected.config?.lazy],
    [
      'dependencies.upstream_manifest_sha256',
      m.dependencies?.upstream_manifest_sha256 ?? null,
      expected.dependencies?.upstream_manifest_sha256 ?? null,
    ],
  ]
  for (const [field, actual, exp] of checks) {
    if (exp === undefined) continue
    if (actual !== exp) {
      return { ok: false, reason: `config/identity mismatch on ${field}: manifest=${actual} expected=${exp}` }
    }
  }

  if (!stageDir || !existsSync(stageDir)) {
    return { ok: false, reason: `stage directory missing: ${stageDir}` }
  }

  const reqEntries = Object.entries(m.artifacts?.required_files ?? {})
  if (reqEntries.length === 0) {
    return { ok: false, reason: `partial build: manifest records zero required_files for stage '${stage}'` }
  }
  for (const [rel, expectedHash] of reqEntries) {
    const full = join(stageDir, rel)
    if (!existsSync(full)) {
      return { ok: false, reason: `missing required artifact '${rel}' in stage '${stage}'` }
    }
    const actualHash = sha256File(full)
    if (actualHash !== expectedHash) {
      return { ok: false, reason: `corrupt artifact hash mismatch for '${rel}': got ${actualHash}, expected ${expectedHash}` }
    }
  }

  if (stage === 'split-esm') {
    const indexPath = join(stageDir, 'index.mjs')
    if (!existsSync(indexPath)) {
      return { ok: false, reason: `missing required artifact 'index.mjs' in stage 'split-esm'` }
    }
    const indexText = readFileSync(indexPath, 'utf8')
    const chunkRefs = new Set()
    for (const match of indexText.matchAll(/['"]\.\/(chunk_[^'"]+\.mjs)['"]/g)) {
      chunkRefs.add(match[1])
    }
    for (const chunkFile of chunkRefs) {
      if (!existsSync(join(stageDir, chunkFile))) {
        return { ok: false, reason: `missing referenced chunk '${chunkFile}' (index.mjs-only partial split)` }
      }
    }
  }

  if (m.artifacts?.tree_sha256) {
    const current = hashDirectoryTree(stageDir, { excludeDirs, pred })
    if (current.tree_sha256 !== m.artifacts.tree_sha256) {
      return {
        ok: false,
        reason: `artifact tree hash mismatch (corrupt or modified files): got ${current.tree_sha256}, expected ${m.artifacts.tree_sha256}`,
      }
    }
  }

  return {
    ok: true,
    manifest: m,
    manifest_sha256: sha256Hex(raw),
    timing: resolveReusedTiming(m, stderrPath),
  }
}

function isPidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false
  try {
    process.kill(pid, 0)
    return true
  } catch (err) {
    if (err?.code === 'EPERM') return true
    return false
  }
}

export function acquireBenchLock(workDir, { owner = 'unwasm-bench', command = process.argv.join(' ') } = {}) {
  mkdirSync(workDir, { recursive: true })
  const lockPath = join(workDir, LOCK_FILENAME)
  const payload = JSON.stringify(
    {
      owner,
      pid: process.pid,
      started_at_utc: new Date().toISOString(),
      hostname: hostname(),
      work_dir: resolve(workDir),
      command,
    },
    null,
    2,
  ) + '\n'

  const tryCreate = () => {
    const fd = openSync(lockPath, 'wx', 0o644)
    try {
      writeSync(fd, payload, 0, 'utf8')
    } finally {
      closeSync(fd)
    }
  }

  let recoveredStale = null
  try {
    tryCreate()
  } catch (err) {
    if (err?.code !== 'EEXIST') throw err
    let existing = null
    try {
      existing = JSON.parse(readFileSync(lockPath, 'utf8'))
    } catch {
      existing = null
    }
    const sameHost = existing && existing.hostname === hostname()
    if (sameHost && existing.pid && !isPidAlive(existing.pid)) {
      recoveredStale = { pid: existing.pid, owner: existing.owner, started_at_utc: existing.started_at_utc }
      try {
        unlinkSync(lockPath)
      } catch {}
      tryCreate()
    } else {
      const who = existing
        ? `owner=${existing.owner} pid=${existing.pid} host=${existing.hostname} started=${existing.started_at_utc}`
        : 'unreadable lock file'
      throw new Error(`concurrent benchmark invocation blocked by ${lockPath} (${who})`)
    }
  }

  let released = false
  const release = () => {
    if (released) return
    released = true
    try {
      if (existsSync(lockPath)) {
        const cur = JSON.parse(readFileSync(lockPath, 'utf8'))
        if (cur?.pid === process.pid) unlinkSync(lockPath)
      }
    } catch {}
  }

  return { lockPath, recoveredStale, release }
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
