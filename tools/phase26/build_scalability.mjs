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

/**
 * Compute a deterministic SHA-256 digest over all files in `rootDir`.
 * Entries are sorted lexicographically by POSIX relative path.
 */
export function hashOutputDirectory(rootDir) {
  const absRoot = resolve(rootDir)
  if (!existsSync(absRoot)) {
    throw new Error(`Output directory does not exist: ${absRoot}`)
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
  for (const rel of relFiles) {
    const full = join(absRoot, rel)
    const buf = readFileSync(full)
    totalBytes += buf.length
    const fileHash = createHash('sha256').update(buf).digest('hex')
    h.update(`${rel}\0${buf.length}\0${fileHash}\n`)
  }
  return {
    file_count: relFiles.length,
    total_bytes: totalBytes,
    sha256: h.digest('hex'),
  }
}

/**
 * Run a build function across multiple concurrency levels (`jobsList`),
 * tracking wall-clock time, speedup relative to the baseline (`jobs === 1`
 * or the first entry), peak process-tree RSS, and deterministic output hash parity.
 */
export async function runScalabilityBenchmark({
  jobsList = [1, 2],
  runBuildFn,
  rootPid = process.pid,
  sampleIntervalMs = 25,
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
  let determinismOk = true
  const determinismMismatches = []

  for (const jobs of jobsList) {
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

    const t0 = performance.now()
    let buildOut
    try {
      buildOut = await runBuildFn(jobs)
    } finally {
      sampleOnce()
      clearInterval(timer)
    }
    const wallMs = Number((performance.now() - t0).toFixed(2))

    let outputHash = null
    if (buildOut && typeof buildOut === 'object' && buildOut.outputDir) {
      outputHash = hashOutputDirectory(buildOut.outputDir)
    } else if (typeof buildOut === 'string' && existsSync(buildOut)) {
      outputHash = hashOutputDirectory(buildOut)
    }

    if (baselineWallMs === null) {
      baselineWallMs = wallMs
    }
    if (outputHash) {
      if (baselineHash === null) {
        baselineHash = outputHash.sha256
      } else if (outputHash.sha256 !== baselineHash) {
        determinismOk = false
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
      wall_ms: wallMs,
      speedup_vs_baseline: speedup,
      peak_tree_rss_bytes: peakRssBytes,
      peak_tree_rss_mib: Number((peakRssBytes / (1024 * 1024)).toFixed(2)),
      peak_process_count: peakProcessCount,
      output_hash: outputHash,
    })
  }

  return {
    ok: determinismOk,
    baseline_jobs: jobsList[0],
    baseline_sha256: baselineHash,
    determinism_ok: determinismOk,
    determinism_mismatches: determinismMismatches,
    runs: results,
  }
}
