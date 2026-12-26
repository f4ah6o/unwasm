#!/usr/bin/env node
// Phase 27-F: Parallel build scalability & process-tree peak RSS harness.
// Measures wall-clock time, speedup vs j=1, process-tree peak RSS across
// parent + descendant worker processes, and deterministic output tree hash
// parity across concurrency levels (e.g., j=1, 2, 4).
//
// Node 18+ compatible (avoids import.meta.dirname).

import { createHash } from 'node:crypto'
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { join, relative, resolve } from 'node:path'
import { performance } from 'node:perf_hooks'

/**
 * Collect the PID and all descendant PIDs of `rootPid` using Linux `/proc`.
 * Falls back to `[rootPid]` on non-Linux systems.
 */
export function collectProcessTreePids(rootPid = process.pid) {
  const target = Number(rootPid)
  if (!Number.isInteger(target) || target <= 0) return []
  if (!existsSync('/proc')) return [target]

  const childrenByParent = new Map()
  let entries
  try {
    entries = readdirSync('/proc')
  } catch {
    return [target]
  }
  for (const name of entries) {
    if (!/^\d+$/.test(name)) continue
    const pid = Number(name)
    try {
      const stat = readFileSync(`/proc/${pid}/stat`, 'utf8')
      const rparen = stat.lastIndexOf(')')
      if (rparen === -1) continue
      const fields = stat.slice(rparen + 2).split(' ')
      // fields[0] = state, fields[1] = ppid
      const ppid = Number(fields[1])
      if (Number.isInteger(ppid)) {
        let list = childrenByParent.get(ppid)
        if (!list) {
          list = []
          childrenByParent.set(ppid, list)
        }
        list.push(pid)
      }
    } catch {
      // Process may have exited between readdir and readFile
    }
  }

  const visited = new Set([target])
  const queue = [target]
  while (queue.length > 0) {
    const cur = queue.shift()
    const kids = childrenByParent.get(cur) || []
    for (const k of kids) {
      if (!visited.has(k)) {
        visited.add(k)
        queue.push(k)
      }
    }
  }
  return Array.from(visited)
}

/**
 * Read resident set size (VmRSS) in bytes for a single PID from `/proc/<pid>/status`.
 * Returns 0 if the process exited or cannot be read.
 */
export function readPidRssBytes(pid) {
  if (pid === process.pid && !existsSync(`/proc/${pid}/status`)) {
    return process.memoryUsage().rss
  }
  try {
    const status = readFileSync(`/proc/${pid}/status`, 'utf8')
    const m = /^VmRSS:\s+(\d+)\s+kB$/m.exec(status)
    if (m) return Number(m[1]) * 1024
  } catch {
    // Process exited or permission denied
  }
  return pid === process.pid ? process.memoryUsage().rss : 0
}

/**
 * Sample the aggregate RSS (bytes) of `rootPid` plus all live descendant processes.
 */
export function sampleProcessTreeRssBytes(rootPid = process.pid) {
  const pids = collectProcessTreePids(rootPid)
  let totalBytes = 0
  for (const pid of pids) {
    totalBytes += readPidRssBytes(pid)
  }
  return {
    root_pid: rootPid,
    process_count: pids.length,
    rss_bytes: totalBytes,
    rss_mib: Number((totalBytes / (1024 * 1024)).toFixed(2)),
  }
}

export const STATUS = Object.freeze({
  PASS: 'PASS',
  FAIL: 'FAIL',
  NOT_RUN: 'NOT_RUN',
  UNVERIFIED: 'UNVERIFIED',
  BLOCKED: 'BLOCKED',
})

const SHA256_HEX_RE = /^[0-9a-f]{64}$/

/**
 * Compute a deterministic SHA-256 digest over all files in `rootDir`.
 * Entries are sorted lexicographically by POSIX relative path.
 * Also records empty files, missing/empty required files, and max file mtime.
 */
export function hashOutputDirectory(rootDir, { requiredFiles = [] } = {}) {
  const absRoot = resolve(rootDir)
  if (!existsSync(absRoot)) {
    throw new Error(`Output directory does not exist: ${absRoot}`)
  }
  const rootStat = statSync(absRoot)
  if (!rootStat.isDirectory()) {
    throw new Error(`Output path is not a directory: ${absRoot}`)
  }
  const relFiles = []
  const walk = (dir) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = join(dir, entry.name)
      if (entry.isDirectory()) {
        walk(full)
      } else if (entry.isFile()) {
        relFiles.push(relative(absRoot, full).split('\\').join('/'))
      }
    }
  }
  walk(absRoot)
  relFiles.sort()

  const h = createHash('sha256')
  let totalBytes = 0
  let maxMtimeMs = 0
  const emptyFiles = []
  const fileSizes = new Map()
  for (const rel of relFiles) {
    const full = join(absRoot, rel)
    const st = statSync(full)
    if (st.mtimeMs > maxMtimeMs) maxMtimeMs = st.mtimeMs
    const buf = readFileSync(full)
    totalBytes += buf.length
    fileSizes.set(rel, buf.length)
    if (buf.length === 0) {
      emptyFiles.push(rel)
    }
    const fileHash = createHash('sha256').update(buf).digest('hex')
    h.update(`${rel}\0${buf.length}\0${fileHash}\n`)
  }

  const missingRequiredFiles = []
  const emptyRequiredFiles = []
  for (const req of requiredFiles) {
    const norm = String(req).split('\\').join('/')
    if (!fileSizes.has(norm)) {
      missingRequiredFiles.push(norm)
    } else if (fileSizes.get(norm) === 0) {
      emptyRequiredFiles.push(norm)
    }
  }

  return {
    file_count: relFiles.length,
    total_bytes: totalBytes,
    sha256: h.digest('hex'),
    max_mtime_ms: maxMtimeMs,
    empty_files: emptyFiles,
    missing_required_files: missingRequiredFiles,
    empty_required_files: emptyRequiredFiles,
  }
}

/**
 * Run a build function across multiple concurrency levels (`jobsList`),
 * tracking wall-clock time, speedup relative to the baseline (`jobs === 1`
 * or the first entry), peak process-tree RSS, and deterministic output hash parity.
 *
 * Enforces strict verification invariants:
 * - Explicit statuses: PASS, FAIL, NOT_RUN, UNVERIFIED, BLOCKED.
 * - Every run must exit cleanly, return an existing non-empty output directory
 *   with non-empty files (and non-empty requiredFiles), and produce a valid SHA-256.
 * - Cross-configuration determinism requires >= 2 valid comparable configurations;
 *   a single configuration reports determinism_status = UNVERIFIED (determinism_ok = false).
 * - Stale output directories (pre-populated & unchanged, or older than run start) fail.
 */
export async function runScalabilityBenchmark({
  jobsList = [1, 2],
  runBuildFn,
  rootPid = process.pid,
  sampleIntervalMs = 25,
  requiredFiles = [],
  expectedFileCount = null,
  outputDirFn = null,
  allowSingleRun = false,
  allowEmptyFiles = false,
  allowStaleOutput = false,
  staleToleranceMs = 50,
} = {}) {
  if (!Array.isArray(jobsList) || jobsList.length === 0) {
    throw new Error('jobsList must be a non-empty array of positive integers')
  }
  for (const j of jobsList) {
    if (!Number.isInteger(j) || j <= 0) {
      throw new Error(`Invalid concurrency level in jobsList: ${j}`)
    }
  }
  if (typeof runBuildFn !== 'function') {
    throw new Error('runBuildFn must be a function')
  }

  const results = []
  let baselineWallMs = null
  let baselineHash = null
  const determinismMismatches = []
  const seenDirSnapshots = new Map()

  for (const jobs of jobsList) {
    let preSnapshot = null
    let expectedDir = null
    if (typeof outputDirFn === 'function') {
      expectedDir = outputDirFn(jobs)
      if (typeof expectedDir === 'string' && existsSync(expectedDir) && statSync(expectedDir).isDirectory()) {
        try {
          preSnapshot = hashOutputDirectory(expectedDir)
        } catch {
          preSnapshot = null
        }
      }
    }

    let peakRssBytes = 0
    let peakProcessCount = 1
    const sampleOnce = () => {
      const s = sampleProcessTreeRssBytes(rootPid)
      if (s.rss_bytes > peakRssBytes) peakRssBytes = s.rss_bytes
      if (s.process_count > peakProcessCount) peakProcessCount = s.process_count
    }

    sampleOnce()
    const timer = setInterval(sampleOnce, sampleIntervalMs)
    if (typeof timer.unref === 'function') timer.unref()

    const runStartEpochMs = Date.now()
    const t0 = performance.now()
    let buildOut
    let buildErr = null
    try {
      buildOut = await runBuildFn(jobs)
    } catch (err) {
      buildErr = err
    } finally {
      sampleOnce()
      clearInterval(timer)
    }
    const wallMs = Number((performance.now() - t0).toFixed(2))

    if (baselineWallMs === null) {
      baselineWallMs = wallMs
    }

    let runStatus = STATUS.PASS
    let reason = null
    let outputHash = null

    if (buildErr !== null) {
      runStatus = STATUS.FAIL
      reason = `build_threw: ${buildErr && buildErr.message ? buildErr.message : String(buildErr)}`
    } else if (buildOut === undefined) {
      runStatus = STATUS.FAIL
      reason = 'undefined_build_result'
    } else if (buildOut === null) {
      runStatus = STATUS.FAIL
      reason = 'null_build_result'
    } else if (typeof buildOut === 'object') {
      if (buildOut.exitCode !== undefined && buildOut.exitCode !== 0) {
        runStatus = STATUS.FAIL
        reason = `nonzero_exit_code: ${buildOut.exitCode}`
      } else if (
        buildOut.status !== undefined &&
        buildOut.status !== 0 &&
        buildOut.status !== STATUS.PASS &&
        buildOut.status !== 'ok'
      ) {
        runStatus = STATUS.FAIL
        reason = `nonzero_exit_status: ${buildOut.status}`
      } else if (buildOut.signal) {
        runStatus = STATUS.FAIL
        reason = `killed_by_signal: ${buildOut.signal}`
      } else if (buildOut.ok === false) {
        runStatus = STATUS.FAIL
        reason = buildOut.reason ? `build_failed: ${buildOut.reason}` : 'build_reported_failure'
      } else if (buildOut.partial === true || buildOut.incomplete === true) {
        runStatus = STATUS.FAIL
        reason = 'partial_artifact'
      }
    }

    let outputDir = null
    if (runStatus === STATUS.PASS) {
      if (typeof buildOut === 'string') {
        outputDir = buildOut
      } else if (buildOut && typeof buildOut === 'object' && typeof buildOut.outputDir === 'string') {
        outputDir = buildOut.outputDir
      }

      if (!outputDir || outputDir.trim() === '') {
        runStatus = STATUS.FAIL
        reason = 'missing_output_dir'
      } else if (!existsSync(outputDir)) {
        runStatus = STATUS.FAIL
        reason = `output_dir_not_found: ${outputDir}`
      } else if (!statSync(outputDir).isDirectory()) {
        runStatus = STATUS.FAIL
        reason = `output_path_not_directory: ${outputDir}`
      }
    }

    if (runStatus === STATUS.PASS && outputDir) {
      const effectiveRequired = [
        ...requiredFiles,
        ...(buildOut && typeof buildOut === 'object' && Array.isArray(buildOut.requiredFiles)
          ? buildOut.requiredFiles
          : []),
      ]
      try {
        outputHash = hashOutputDirectory(outputDir, { requiredFiles: effectiveRequired })
      } catch (err) {
        runStatus = STATUS.FAIL
        reason = `hash_failed: ${err && err.message ? err.message : String(err)}`
      }
    }

    if (runStatus === STATUS.PASS && outputHash) {
      const effectiveExpectedCount =
        buildOut && typeof buildOut === 'object' && Number.isInteger(buildOut.expectedFileCount)
          ? buildOut.expectedFileCount
          : expectedFileCount

      if (!SHA256_HEX_RE.test(outputHash.sha256 || '')) {
        runStatus = STATUS.FAIL
        reason = 'invalid_output_hash'
      } else if (outputHash.file_count === 0) {
        runStatus = STATUS.FAIL
        reason = 'empty_output_dir'
      } else if (outputHash.missing_required_files.length > 0) {
        runStatus = STATUS.FAIL
        reason = `missing_required_files: ${outputHash.missing_required_files.join(', ')}`
      } else if (outputHash.empty_required_files.length > 0) {
        runStatus = STATUS.FAIL
        reason = `empty_required_files: ${outputHash.empty_required_files.join(', ')}`
      } else if (!allowEmptyFiles && outputHash.empty_files.length > 0) {
        runStatus = STATUS.FAIL
        reason = `empty_artifact_files: ${outputHash.empty_files.join(', ')}`
      } else if (outputHash.total_bytes === 0) {
        runStatus = STATUS.FAIL
        reason = 'zero_total_bytes'
      } else if (effectiveExpectedCount !== null && outputHash.file_count < effectiveExpectedCount) {
        runStatus = STATUS.FAIL
        reason = `incomplete_file_count: expected ${effectiveExpectedCount}, got ${outputHash.file_count}`
      }
    }

    if (runStatus === STATUS.PASS && outputHash && outputDir && !allowStaleOutput) {
      const absOut = resolve(outputDir)
      const priorSnap = preSnapshot || seenDirSnapshots.get(absOut) || null
      if (
        priorSnap &&
        priorSnap.file_count > 0 &&
        priorSnap.sha256 === outputHash.sha256 &&
        outputHash.max_mtime_ms <= priorSnap.max_mtime_ms
      ) {
        runStatus = STATUS.FAIL
        reason = 'stale_output_directory: unchanged from pre-existing snapshot'
      } else if (!priorSnap && outputHash.max_mtime_ms < runStartEpochMs - staleToleranceMs) {
        runStatus = STATUS.FAIL
        reason = 'stale_output_directory: artifacts older than run start'
      }
      seenDirSnapshots.set(absOut, outputHash)
    } else if (outputHash && outputDir) {
      seenDirSnapshots.set(resolve(outputDir), outputHash)
    }

    if (runStatus === STATUS.PASS && outputHash) {
      if (baselineHash === null) {
        baselineHash = outputHash.sha256
      } else if (outputHash.sha256 !== baselineHash) {
        determinismMismatches.push({
          jobs,
          expected_sha256: baselineHash,
          actual_sha256: outputHash.sha256,
        })
      }
    }

    const speedup = wallMs > 0 ? Number((baselineWallMs / wallMs).toFixed(2)) : 1
    results.push({
      jobs,
      status: runStatus,
      reason,
      wall_ms: wallMs,
      speedup_vs_baseline: speedup,
      peak_tree_rss_bytes: peakRssBytes,
      peak_tree_rss_mib: Number((peakRssBytes / (1024 * 1024)).toFixed(2)),
      peak_process_count: peakProcessCount,
      output_hash: runStatus === STATUS.PASS ? outputHash : null,
    })
  }

  const validRuns = results.filter(
    (r) => r.status === STATUS.PASS && r.output_hash && SHA256_HEX_RE.test(r.output_hash.sha256 || ''),
  )
  const allRunsPassed = results.length > 0 && validRuns.length === results.length

  let determinismStatus = STATUS.UNVERIFIED
  let determinismOk = false
  let overallStatus = STATUS.FAIL
  let ok = false

  if (!allRunsPassed) {
    determinismStatus = STATUS.FAIL
    determinismOk = false
    overallStatus = STATUS.FAIL
    ok = false
  } else if (validRuns.length < 2) {
    determinismStatus = STATUS.UNVERIFIED
    determinismOk = false
    overallStatus = allowSingleRun ? STATUS.PASS : STATUS.UNVERIFIED
    ok = Boolean(allowSingleRun && baselineHash !== null)
  } else if (determinismMismatches.length > 0) {
    determinismStatus = STATUS.FAIL
    determinismOk = false
    overallStatus = STATUS.FAIL
    ok = false
  } else {
    determinismStatus = STATUS.PASS
    determinismOk = true
    overallStatus = STATUS.PASS
    ok = true
  }

  return {
    ok,
    status: overallStatus,
    baseline_jobs: jobsList[0],
    baseline_sha256: baselineHash,
    determinism_ok: determinismOk,
    determinism_status: determinismStatus,
    determinism_mismatches: determinismMismatches,
    runs: results,
  }
}
