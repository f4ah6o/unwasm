// Failure reducer for the Phase 20 differential harness.
//
// Given a failing case (master seed + case id + failing backend + input
// vector), greedily removes prologue statements, body statements, unwraps
// blocks/ifs/loops, and simplifies the return expression while the differential
// mismatch between the original Wasm (V8) and the failing backend persists.
// Every candidate module is re-validated by wat2wasm and re-transpiled, so an
// accepted reduction is always a real, independently reproducible failure.
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { generateCase, renderModule, renderFuncBody, GLOBAL_COUNT } from './generator.mjs'
import { writeRunner } from './runner.mjs'
import { diffObservations, runCandidate, runOracle, summarizeObservation } from './observe.mjs'

const MAX_BUF = 64 * 1024 * 1024

function run(cwd, cmd, args) {
  try {
    return execFileSync(cmd, args, { cwd, maxBuffer: MAX_BUF, stdio: ['pipe', 'pipe', 'pipe'] })
  } catch (e) {
    const err = new Error(
      `command failed: ${cmd} ${args.join(' ')}\n${e.stdout ? e.stdout.toString('utf8') : ''}\n${e.stderr ? e.stderr.toString('utf8') : ''}`,
    )
    err.stdout = e.stdout ? e.stdout.toString('utf8') : ''
    err.stderr = e.stderr ? e.stderr.toString('utf8') : ''
    throw err
  }
}

function findRunnerJs(dir) {
  for (const rel of readdirSync(dir, { recursive: true })) {
    const s = String(rel)
    if (s.endsWith('/runner_js.js') || s === 'runner_js.js') return join(dir, s)
  }
  return null
}

export function cloneCase(c) {
  return JSON.parse(JSON.stringify(c))
}

// Build the single-case module, transpile it with the given backend, build the
// JS runner and return an async predicate function `(args) => diffFields`.
export async function makeChecker({ masterSeed, caseAst, backend, workDir, wat2wasm, moon, trialTag = 't' }) {
  const dir = join(workDir, 'trial-' + trialTag)
  rmSync(dir, { recursive: true, force: true })
  mkdirSync(dir, { recursive: true })
  const watPath = join(dir, 'case.wat')
  const wasmPath = join(dir, 'case.wasm')
  writeFileSync(watPath, renderModule({ cases: [caseAst], globals: caseAst.globals, data: caseAst.data }))
  run(dir, wat2wasm, [watPath, '-o', wasmPath])
  const wasmBytes = readFileSync(wasmPath)
  const compiled = new WebAssembly.Module(wasmBytes)
  const outDir = join(dir, 'gen')
  const modName = 'p20shrink' + String(trialTag).replace(/[^a-z0-9]/gi, '')
  run(dir, backend.cli, [wasmPath, outDir, modName, ...(backend.args || [])])
  writeRunner(outDir, modName, 1)
  run(outDir, moon, ['build', '--target', 'js', '--release', 'runner_js'])
  const jsPath = findRunnerJs(outDir)
  if (!jsPath) throw new Error('runner_js.js not found')
  const runner = await import(pathToFileURL(jsPath).href + `?t=${trialTag}&r=${Math.random()}`)
  return {
    wasmBytes,
    watPath,
    async check(args) {
      const expected = runOracle(compiled, 'f0', args)
      const got = runCandidate(runner, 0, args)
      return { diffs: diffObservations(expected, got), expected, got }
    },
  }
}

// Enumerate one-step reductions of a case AST. Each candidate is a cloned AST.
export function* oneStepReductions(c) {
  // 1. Remove a prologue statement.
  for (let i = 0; i < c.prologue.length; i++) {
    const d = cloneCase(c)
    d.prologue.splice(i, 1)
    yield { desc: `remove prologue[${i}] (${c.prologue[i].sub || c.prologue[i].kind})`, ast: d }
  }
  // 2. Recursive reductions of body statements.
  function* reduceList(list, path) {
    for (let i = 0; i < list.length; i++) {
      const s = list[i]
      // Remove the whole statement.
      {
        const d = cloneCase(c)
        const arr = getAt(d, path)
        arr.splice(i, 1)
        yield { desc: `remove ${path}[${i}] (${s.kind})`, ast: d }
      }
      if (s.kind === 'if') {
        // Replace if with its then branch.
        {
          const d = cloneCase(c)
          const arr = getAt(d, path)
          arr.splice(i, 1, ...s.then)
          yield { desc: `unwrap if-then ${path}[${i}]`, ast: d }
        }
        if (s.else.length > 0) {
          const d = cloneCase(c)
          const arr = getAt(d, path)
          arr.splice(i, 1, ...s.else)
          yield { desc: `unwrap if-else ${path}[${i}]`, ast: d }
        }
        for (const sub of reduceList(s.then, [...path, i, 'then'])) {
          yield sub
        }
        for (const sub of reduceList(s.else, [...path, i, 'else'])) {
          yield sub
        }
      } else if (s.kind === 'block') {
        for (const [name, arrName] of [['before', 'before'], ['after', 'after']]) {
          for (const sub of reduceList(s[arrName], [...path, i, arrName])) {
            yield sub
          }
        }
        {
          const d = cloneCase(c)
          const arr = getAt(d, path)
          arr.splice(i, 1, ...s.before, ...s.after)
          yield { desc: `unwrap block ${path}[${i}]`, ast: d }
        }
      } else if (s.kind === 'loop') {
        for (const sub of reduceList(s.body, [...path, i, 'body'])) {
          yield sub
        }
      }
    }
  }
  yield* reduceList(c.stmts, ['stmts'])
  // 3. Simplify the return expression.
  const rets = [
    '(local.get $l0)',
    '(local.get $l1)',
    '(local.get $p0)',
    '(local.get $p1)',
    '(global.get $g0)',
    '(i32.const 0)',
    '(i32.const 1)',
    '(i32.add (local.get $l0) (local.get $l1))',
    '(i32.add (local.get $p0) (local.get $p1))',
  ]
  for (const r of rets) {
    if (r === c.ret) continue
    const d = cloneCase(c)
    d.ret = r
    yield { desc: `ret := ${r}`, ast: d }
  }
}

function getAt(c, path) {
  let cur = c
  for (const p of path) cur = cur[p]
  return cur
}

export async function shrinkFailure({ masterSeed, caseId, args, backend, workDir, wat2wasm, moon, maxTrials = 60, log = () => {} }) {
  let current = generateCase(masterSeed, caseId)
  let trials = 0
  let accepted = 0
  const history = []
  const checker0 = await makeChecker({ masterSeed, caseAst: current, backend, workDir, wat2wasm, moon, trialTag: 'init' })
  const first = await checker0.check(args)
  if (first.diffs.length === 0) {
    return { shrunk: false, reason: 'failure did not reproduce in isolation', trials: 0, caseAst: current, diffs: [] }
  }
  let bestDiffs = first.diffs
  let changed = true
  while (changed && trials < maxTrials) {
    changed = false
    for (const cand of oneStepReductions(current)) {
      if (trials >= maxTrials) break
      trials += 1
      let checker
      try {
        checker = await makeChecker({ masterSeed, caseAst: cand.ast, backend, workDir, wat2wasm, moon, trialTag: 's' + trials })
      } catch (e) {
        // Invalid reduction (e.g. removed a local that was still needed): skip.
        history.push({ trial: trials, desc: cand.desc, accepted: false, invalid: true })
        continue
      }
      let res
      try {
        res = await checker.check(args)
      } catch (e) {
        history.push({ trial: trials, desc: cand.desc, accepted: false, error: String(e.message || e) })
        continue
      }
      if (res.diffs.length > 0) {
        current = cand.ast
        bestDiffs = res.diffs
        accepted += 1
        changed = true
        history.push({ trial: trials, desc: cand.desc, accepted: true, diffs: res.diffs })
        log(`[shrink] trial ${trials}: ACCEPT ${cand.desc} -> diffs=${res.diffs.join(',')}`)
        break
      } else {
        history.push({ trial: trials, desc: cand.desc, accepted: false })
      }
    }
  }
  const finalChecker = await makeChecker({ masterSeed, caseAst: current, backend, workDir, wat2wasm, moon, trialTag: 'final' })
  const finalRes = await finalChecker.check(args)
  return {
    shrunk: accepted > 0,
    trials,
    accepted,
    caseAst: current,
    diffs: finalRes.diffs,
    expected: summarizeObservation(finalRes.expected),
    got: summarizeObservation(finalRes.got),
    wat: readFileSync(finalChecker.watPath, 'utf8'),
    history,
  }
}
