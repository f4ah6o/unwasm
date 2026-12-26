#!/usr/bin/env node
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import {
  collectProcessTreePids,
  hashOutputDirectory,
  runScalabilityBenchmark,
  sampleProcessTreeRssBytes,
} from './build_scalability.mjs'

test('sampleProcessTreeRssBytes includes current process and spawned child process', async () => {
  const child = spawn(process.execPath, ['-e', 'const buf = Buffer.alloc(4 * 1024 * 1024, 1); setTimeout(() => { void buf[0] }, 1500)'], {
    stdio: 'ignore',
  })
  try {
    await new Promise((r) => setTimeout(r, 150))
    const pids = collectProcessTreePids(process.pid)
    assert.ok(pids.includes(process.pid), 'must include current process PID')
    if (process.platform === 'linux') {
      assert.ok(pids.includes(child.pid), 'must include child process PID on Linux')
    }
    const sample = sampleProcessTreeRssBytes(process.pid)
    assert.ok(sample.rss_bytes > 0, 'aggregate RSS must be positive')
    assert.ok(sample.rss_mib > 0, 'aggregate RSS MiB must be positive')
    assert.ok(sample.process_count >= 1)
  } finally {
    child.kill('SIGTERM')
    await new Promise((r) => child.once('exit', r))
  }
})

test('hashOutputDirectory produces identical SHA-256 for identical trees and detects 1-byte change', () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-hash-'))
  try {
    const dirA = join(root, 'a')
    const dirB = join(root, 'b')
    mkdirSync(join(dirA, 'sub'), { recursive: true })
    mkdirSync(join(dirB, 'sub'), { recursive: true })
    writeFileSync(join(dirA, 'chunk_000.mjs'), 'export const x = 1;\n')
    writeFileSync(join(dirA, 'sub', 'meta.json'), '{"v":1}\n')
    writeFileSync(join(dirB, 'sub', 'meta.json'), '{"v":1}\n')
    writeFileSync(join(dirB, 'chunk_000.mjs'), 'export const x = 1;\n')

    const hA = hashOutputDirectory(dirA)
    const hB = hashOutputDirectory(dirB)
    assert.equal(hA.file_count, 2)
    assert.equal(hA.sha256, hB.sha256)

    writeFileSync(join(dirB, 'chunk_000.mjs'), 'export const x = 2;\n')
    const hB2 = hashOutputDirectory(dirB)
    assert.notEqual(hA.sha256, hB2.sha256)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('runScalabilityBenchmark verifies determinism parity and computes speedup & peak RSS', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-scale-'))
  try {
    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      sampleIntervalMs: 10,
      runBuildFn: async (jobs) => {
        const outDir = join(root, `out_j${jobs}`)
        mkdirSync(outDir, { recursive: true })
        // Simulate 4 work units executed with `jobs` concurrency
        const delayMs = jobs === 1 ? 80 : 35
        await new Promise((r) => setTimeout(r, delayMs))
        for (let i = 0; i < 4; i++) {
          writeFileSync(join(outDir, `chunk_${i}.mjs`), `export const c${i} = ${i};\n`)
        }
        return { outputDir: outDir }
      },
    })
    assert.equal(res.ok, true)
    assert.equal(res.determinism_ok, true)
    assert.equal(res.runs.length, 2)
    assert.equal(res.runs[0].jobs, 1)
    assert.equal(res.runs[1].jobs, 2)
    assert.ok(res.runs[1].speedup_vs_baseline > 1.2, `expected speedup > 1.2x, got ${res.runs[1].speedup_vs_baseline}`)
    assert.ok(res.runs[0].peak_tree_rss_bytes > 0)
    assert.equal(res.runs[0].output_hash.sha256, res.runs[1].output_hash.sha256)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('runScalabilityBenchmark flags nondeterministic output mismatch across concurrency levels', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-nondet-'))
  try {
    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      sampleIntervalMs: 10,
      runBuildFn: async (jobs) => {
        const outDir = join(root, `out_j${jobs}`)
        mkdirSync(outDir, { recursive: true })
        writeFileSync(join(outDir, 'chunk_0.mjs'), `export const jobs = ${jobs};\n`)
        return { outputDir: outDir }
      },
    })
    assert.equal(res.ok, false)
    assert.equal(res.determinism_ok, false)
    assert.equal(res.determinism_mismatches.length, 1)
    assert.equal(res.determinism_mismatches[0].jobs, 2)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('runScalabilityBenchmark rejects invalid jobsList', async () => {
  await assert.rejects(() => runScalabilityBenchmark({ jobsList: [], runBuildFn: async () => {} }), /non-empty/)
  await assert.rejects(() => runScalabilityBenchmark({ jobsList: [0], runBuildFn: async () => {} }), /Invalid concurrency/)
  await assert.rejects(() => runScalabilityBenchmark({ jobsList: [-2], runBuildFn: async () => {} }), /Invalid concurrency/)
})
