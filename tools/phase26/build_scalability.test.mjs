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

test('A1-01: undefined build result fails with non-null check and FAIL status', async () => {
  const res = await runScalabilityBenchmark({
    jobsList: [1, 2],
    runBuildFn: async () => undefined,
  })
  assert.equal(res.ok, false)
  assert.equal(res.status, 'FAIL')
  assert.equal(res.determinism_ok, false)
  assert.equal(res.determinism_status, 'FAIL')
  assert.equal(res.baseline_sha256, null)
  assert.equal(res.runs[0].status, 'FAIL')
  assert.equal(res.runs[0].reason, 'undefined_build_result')
})

test('A1-02: null build result fails with FAIL status', async () => {
  const res = await runScalabilityBenchmark({
    jobsList: [1, 2],
    runBuildFn: async () => null,
  })
  assert.equal(res.ok, false)
  assert.equal(res.status, 'FAIL')
  assert.equal(res.determinism_ok, false)
  assert.equal(res.baseline_sha256, null)
  assert.equal(res.runs[0].reason, 'null_build_result')
})

test('A1-03: empty output directory fails', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-empty-'))
  try {
    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      runBuildFn: async (jobs) => {
        const outDir = join(root, `out_j${jobs}`)
        mkdirSync(outDir, { recursive: true })
        return { outputDir: outDir }
      },
    })
    assert.equal(res.ok, false)
    assert.equal(res.status, 'FAIL')
    assert.equal(res.determinism_ok, false)
    assert.equal(res.baseline_sha256, null)
    assert.equal(res.runs[0].reason, 'empty_output_dir')
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('A1-04: missing output directory fails', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-missing-'))
  try {
    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      runBuildFn: async (jobs) => ({ outputDir: join(root, `does_not_exist_j${jobs}`) }),
    })
    assert.equal(res.ok, false)
    assert.equal(res.status, 'FAIL')
    assert.equal(res.determinism_ok, false)
    assert.equal(res.baseline_sha256, null)
    assert.match(res.runs[0].reason, /output_dir_not_found/)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('A1-05: empty required files fail', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-reqempty-'))
  try {
    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      requiredFiles: ['index.mjs'],
      runBuildFn: async (jobs) => {
        const outDir = join(root, `out_j${jobs}`)
        mkdirSync(outDir, { recursive: true })
        writeFileSync(join(outDir, 'index.mjs'), '')
        writeFileSync(join(outDir, 'chunk_0.mjs'), 'export const a = 1;\n')
        return { outputDir: outDir }
      },
    })
    assert.equal(res.ok, false)
    assert.equal(res.status, 'FAIL')
    assert.equal(res.determinism_ok, false)
    assert.match(res.runs[0].reason, /empty_required_files/)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('A1-06: one successful and one missing result fails overall', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-onemiss-'))
  try {
    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      runBuildFn: async (jobs) => {
        if (jobs === 2) return { outputDir: join(root, 'missing_j2') }
        const outDir = join(root, 'out_j1')
        mkdirSync(outDir, { recursive: true })
        writeFileSync(join(outDir, 'index.mjs'), 'export const x = 1;\n')
        return { outputDir: outDir }
      },
    })
    assert.equal(res.ok, false)
    assert.equal(res.status, 'FAIL')
    assert.equal(res.determinism_ok, false)
    assert.equal(res.determinism_status, 'FAIL')
    assert.equal(res.runs[0].status, 'PASS')
    assert.equal(res.runs[1].status, 'FAIL')
    assert.match(res.runs[1].reason, /output_dir_not_found/)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('A1-07: single configuration reports UNVERIFIED determinism and ok: false by default', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-single-'))
  try {
    const res = await runScalabilityBenchmark({
      jobsList: [1],
      runBuildFn: async () => {
        const outDir = join(root, 'out_j1')
        mkdirSync(outDir, { recursive: true })
        writeFileSync(join(outDir, 'index.mjs'), 'export const x = 1;\n')
        return { outputDir: outDir }
      },
    })
    assert.equal(res.ok, false)
    assert.equal(res.status, 'UNVERIFIED')
    assert.equal(res.determinism_ok, false)
    assert.equal(res.determinism_status, 'UNVERIFIED')
    assert.equal(res.runs[0].status, 'PASS')
    assert.match(res.baseline_sha256, /^[0-9a-f]{64}$/)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('A1-08: failed child process (non-zero exitCode or thrown error) fails', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-failchild-'))
  try {
    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      runBuildFn: async (jobs) => {
        const outDir = join(root, `out_j${jobs}`)
        mkdirSync(outDir, { recursive: true })
        writeFileSync(join(outDir, 'index.mjs'), 'export const x = 1;\n')
        if (jobs === 1) return { outputDir: outDir, exitCode: 2 }
        throw new Error('child exited with code 1')
      },
    })
    assert.equal(res.ok, false)
    assert.equal(res.status, 'FAIL')
    assert.equal(res.baseline_sha256, null)
    assert.match(res.runs[0].reason, /nonzero_exit_code: 2/)
    assert.match(res.runs[1].reason, /build_threw/)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('A1-09: partially written artifact (flag, empty file, or missing expected count) fails', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-partial-'))
  try {
    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      expectedFileCount: 2,
      runBuildFn: async (jobs) => {
        const outDir = join(root, `out_j${jobs}`)
        mkdirSync(outDir, { recursive: true })
        writeFileSync(join(outDir, 'chunk_0.mjs'), 'export const x = 1;\n')
        if (jobs === 1) return { outputDir: outDir, partial: true }
        return { outputDir: outDir }
      },
    })
    assert.equal(res.ok, false)
    assert.equal(res.status, 'FAIL')
    assert.equal(res.runs[0].reason, 'partial_artifact')
    assert.match(res.runs[1].reason, /incomplete_file_count/)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('A1-10: different worker output fails cross-config determinism', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-workerdiff-'))
  try {
    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      runBuildFn: async (jobs) => {
        const outDir = join(root, `out_j${jobs}`)
        mkdirSync(outDir, { recursive: true })
        writeFileSync(join(outDir, 'worker.mjs'), `export const worker = ${jobs};\n`)
        return { outputDir: outDir }
      },
    })
    assert.equal(res.ok, false)
    assert.equal(res.status, 'FAIL')
    assert.equal(res.determinism_ok, false)
    assert.equal(res.determinism_status, 'FAIL')
    assert.equal(res.determinism_mismatches.length, 1)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('A1-11: stale output directory (pre-populated and unchanged) fails', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-stale-'))
  try {
    const outJ1 = join(root, 'out_j1')
    const outJ2 = join(root, 'out_j2')
    mkdirSync(outJ1, { recursive: true })
    mkdirSync(outJ2, { recursive: true })
    writeFileSync(join(outJ1, 'index.mjs'), 'export const old = 1;\n')
    writeFileSync(join(outJ2, 'index.mjs'), 'export const old = 1;\n')

    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      outputDirFn: (jobs) => join(root, `out_j${jobs}`),
      runBuildFn: async (jobs) => ({ outputDir: join(root, `out_j${jobs}`) }),
    })
    assert.equal(res.ok, false)
    assert.equal(res.status, 'FAIL')
    assert.equal(res.determinism_ok, false)
    assert.match(res.runs[0].reason, /stale_output_directory/)
    assert.match(res.runs[1].reason, /stale_output_directory/)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test('A1-12: previous successful build followed by failure leaving previous output fails', async () => {
  const root = mkdtempSync(join(tmpdir(), 'unwasm-prevokfail-'))
  try {
    const sharedOut = join(root, 'shared_out')
    const res = await runScalabilityBenchmark({
      jobsList: [1, 2],
      outputDirFn: () => sharedOut,
      runBuildFn: async (jobs) => {
        if (jobs === 1) {
          mkdirSync(sharedOut, { recursive: true })
          writeFileSync(join(sharedOut, 'index.mjs'), 'export const ok = 1;\n')
          return { outputDir: sharedOut }
        }
        // Second build fails while leaving previous output on disk
        return { outputDir: sharedOut, exitCode: 1 }
      },
    })
    assert.equal(res.ok, false)
    assert.equal(res.status, 'FAIL')
    assert.equal(res.determinism_ok, false)
    assert.equal(res.runs[0].status, 'PASS')
    assert.equal(res.runs[1].status, 'FAIL')
    assert.match(res.runs[1].reason, /nonzero_exit_code: 1/)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

