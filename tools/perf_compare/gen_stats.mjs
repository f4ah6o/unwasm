// Machine-readable observation helpers for perf_compare (Phase 19).
//
// These helpers never invent measurements:
// - CLI counters are parsed from the transpiler's own stdout lines
//   `ssa_simplify=[rule=count,...]` and (optional) `ssa_rejected=[key=count,...]`.
// - Artifact fingerprints are SHA-256 over freshly generated files.
// - Function-level fingerprints split generated .mbt files into top-level
//   `fn` blocks so a report can say which functions actually changed.
import { createHash } from 'node:crypto'
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'

export function sha256Hex(data) {
  return createHash('sha256').update(data).digest('hex')
}

function parseCountList(inner, label) {
  const out = {}
  const trimmed = inner.trim()
  if (trimmed === '') return out
  for (const raw of trimmed.split(',')) {
    const item = raw.trim()
    const m = /^([^=]+)=(\d+)$/.exec(item)
    if (!m) throw new Error(`malformed ${label} entry: ${JSON.stringify(item)}`)
    const key = m[1].trim()
    if (key === '' || Object.prototype.hasOwnProperty.call(out, key)) {
      throw new Error(`malformed ${label} key: ${JSON.stringify(key)}`)
    }
    out[key] = Number(m[2])
  }
  return out
}

// Parse the last occurrence of each counter group in transpiler stdout.
// `applied` is null when no `ssa_simplify=[...]` line was printed; `rejected`
// is null when the CLI did not print `ssa_rejected=[...]` (the CLI omits the
// group when there is nothing to report).
export function parseCliStats(stdout) {
  const text = String(stdout ?? '')
  const appliedMatches = [...text.matchAll(/\bssa_simplify=\[([^\]]*)\]/g)]
  const rejectedMatches = [...text.matchAll(/\bssa_rejected=\[([^\]]*)\]/g)]
  const generatedMatches = [...text.matchAll(/\bGenerated (\d+) files in /g)]
  const rejectedParsed = rejectedMatches.length ? parseCountList(rejectedMatches.at(-1)[1], 'ssa_rejected') : null
  return {
    applied: appliedMatches.length ? parseCountList(appliedMatches.at(-1)[1], 'ssa_simplify') : null,
    // The CLI omits the group when there is nothing to report; normalize an
    // explicitly empty group to null as well so "no rejections" has one shape.
    rejected: rejectedParsed && Object.keys(rejectedParsed).length > 0 ? rejectedParsed : null,
    generated_files: generatedMatches.length ? Number(generatedMatches.at(-1)[1]) : null,
  }
}

function listFilesRec(dir) {
  const out = []
  function rec(d, prefix) {
    for (const ent of readdirSync(d, { withFileTypes: true })) {
      const rel = prefix ? `${prefix}/${ent.name}` : ent.name
      const full = join(d, ent.name)
      if (ent.isDirectory()) {
        if (ent.name === '_build' || ent.name === 'target' || ent.name === '.git') continue
        rec(full, rel)
      } else {
        out.push({ rel, full })
      }
    }
  }
  rec(dir, '')
  return out.sort((a, b) => (a.rel < b.rel ? -1 : a.rel > b.rel ? 1 : 0))
}

// Extract top-level function blocks from a generated MoonBit source file.
// Generated chunk files separate top-level definitions with `///|` lines.
export function extractFunctionBlocks(source) {
  const blocks = []
  for (const part of String(source).split(/^\/\/\/\|[ \t]*\r?$/m)) {
    const text = part.trim()
    const m = /^(?:pub\s+)?fn\s+([A-Za-z_][A-Za-z0-9_$]*)/.exec(text)
    if (m) blocks.push({ name: m[1], text })
  }
  return blocks
}

// Fingerprint every file under a generated output directory. Must be called
// before benchmark runner files are added to the directory.
export function inspectGeneratedDir(dir) {
  const files = listFilesRec(dir)
  const genFiles = {}
  const genFunctions = {}
  const genChunkFunctions = {}
  let genBytes = 0
  const seenFunctionKeys = new Set()
  for (const { rel, full } of files) {
    const buf = readFileSync(full)
    genBytes += buf.length
    genFiles[rel] = sha256Hex(buf)
    if (rel.endsWith('.mbt')) {
      for (const block of extractFunctionBlocks(buf.toString('utf8'))) {
        // First occurrence keeps its plain name; later duplicates from the
        // same or another file are qualified with their source file.
        let key = block.name
        if (seenFunctionKeys.has(key)) {
          key = `${rel}#${block.name}`
          let n = 2
          while (seenFunctionKeys.has(key)) key = `${rel}#${block.name}#${n++}`
        }
        seenFunctionKeys.add(key)
        const hash = sha256Hex(Buffer.from(block.text, 'utf8'))
        genFunctions[key] = hash
        // Wasm functions are emitted into chunk_*/funcs.mbt; runtime/library
        // helpers live elsewhere and are tracked separately.
        if (/^chunk_\d+\//.test(rel)) genChunkFunctions[key] = hash
      }
    }
  }
  return {
    gen_sha256: sha256Hex(Buffer.from(Object.entries(genFiles).map(([k, v]) => `${k}\0${v}\n`).join(''), 'utf8')),
    gen_bytes: genBytes,
    gen_file_count: files.length,
    gen_files: genFiles,
    gen_functions: genFunctions,
    gen_chunk_functions: genChunkFunctions,
  }
}

// Compare two function fingerprint maps. Returns sorted lists so reports are
// deterministic.
export function diffFunctions(refFunctions, candidateFunctions) {
  if (!refFunctions || !candidateFunctions) return null
  const changed = []
  const added = []
  const removed = []
  for (const [name, hash] of Object.entries(candidateFunctions)) {
    if (!Object.prototype.hasOwnProperty.call(refFunctions, name)) added.push(name)
    else if (refFunctions[name] !== hash) changed.push(name)
  }
  for (const name of Object.keys(refFunctions)) {
    if (!Object.prototype.hasOwnProperty.call(candidateFunctions, name)) removed.push(name)
  }
  changed.sort()
  added.sort()
  removed.sort()
  return { changed, added, removed, changed_count: changed.length + added.length + removed.length }
}
