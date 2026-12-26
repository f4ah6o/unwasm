#!/usr/bin/env node
// Phase 28 Agent A3: Regression tests for cross-cutting verification-integrity fixes
// across tools/phase20 through tools/phase26.

import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { resolve, dirname } from 'node:path'
import test from 'node:test'
import { fileURLToPath } from 'node:url'

const __dirname = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(__dirname, '..', '..')

function readRepoFile(relPath) {
  return readFileSync(resolve(repoRoot, relPath), 'utf8')
}

test('A3: duckdb_sql_workload guards empty checks.every()', () => {
  const src = readRepoFile('tools/phase20/duckdb_sql_workload.mjs')
  assert.match(src, /rec\.checks\.length\s*>\s*0\s*&&\s*rec\.checks\.every\(Boolean\)/)
  assert.match(src, /'unverified'/)
})

test('A3: unkernel.mjs guards empty samples.every()', () => {
  const src = readRepoFile('tools/phase20/unkernel.mjs')
  assert.match(src, /samples\.length\s*>\s*0\s*&&\s*samples\.every\(\(s\)\s*=>\s*s\.reached_shell\)/)
})

test('A3: unkernel_original.mjs guards empty runs.every()', () => {
  const src = readRepoFile('tools/phase20/unkernel_original.mjs')
  assert.match(src, /pass_all:\s*runs\.length\s*>\s*0\s*&&\s*runs\.every\(/)
})

test('A3: phase23/run.mjs requires boot.js to exist and pure_js_audit to pass', () => {
  const src = readRepoFile('tools/phase23/run.mjs')
  assert.match(src, /const bootExists = existsSync\(bootJs\)/)
  assert.match(src, /const ok = bootExists && pureOk/)
  assert.match(src, /boot\.js missing after build/)
})

test('A3: duckdb_e2e_bench.mjs guards empty qRuns, runs, and genRuns every() calls', () => {
  const src = readRepoFile('tools/phase25/duckdb_e2e_bench.mjs')
  assert.match(src, /pass_all:\s*qRuns\.length\s*>\s*0\s*&&\s*qRuns\.every\(/)
  assert.match(src, /all_passed:\s*runs\.length\s*>\s*0\s*&&\s*runs\.every\(/)
  assert.match(src, /genRuns\.length\s*>\s*0\s*&&\s*genRuns\.every\(/)
})

test('A3: unkernel_pure_js_boot.mjs guards empty runs.every()', () => {
  const src = readRepoFile('tools/phase25/unkernel_pure_js_boot.mjs')
  assert.match(src, /const allOk = runs\.length\s*>\s*0\s*&&\s*runs\.every\(\(r\)\s*=>\s*r\.ok\)/)
})

test('A3: phase26 build_scalability and browser_compat never use import.meta.dirname', () => {
  for (const f of [
    'tools/phase26/build_scalability.mjs',
    'tools/phase26/build_scalability.test.mjs',
    'tools/phase26/browser_compat.mjs',
    'tools/phase26/browser_compat.test.mjs',
  ]) {
    const codeOnly = readRepoFile(f)
      .split('\n')
      .filter((line) => !line.trimStart().startsWith('//'))
      .join('\n')
    assert.ok(!codeOnly.includes('import.meta.dirname'), `${f} must not use import.meta.dirname`)
  }
})
