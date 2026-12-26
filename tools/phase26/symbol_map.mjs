#!/usr/bin/env node
/**
 * Phase 26 side-effect-free reverse symbol map generator for unwasm-generated
 * MoonBit + split/bundled ESM JS artifacts.
 *
 * Never modifies production JS files. Maps minified/short JS function names
 * (e.g. `$aZ`, `$cZ`, `f_123`, chunk exports, or MoonBit-mangled `_M0*` names)
 * back to:
 *   - Wasm function index
 *   - Original Wasm function name (from `// wasm func #N:` comments, Wasm name
 *     section, or w2m_meta.json when available)
 *   - MoonBit function name, chunk name, and `.mbt` file/line location
 *   - Generated JS chunk file, JS function name, and byte/line size
 */
import { existsSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { basename, dirname, join, relative, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const __dirname = dirname(fileURLToPath(import.meta.url))
export const SYMBOL_MAP_SCHEMA = 'unwasm-phase26-symbol-map-v1'

function cmpCodeUnit(a, b) {
  return a < b ? -1 : a > b ? 1 : 0
}

function walkFiles(dir, pred, excludeDirs = ['_build', 'node_modules', '.git']) {
  const out = []
  if (!dir || !existsSync(dir)) return out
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
        const rel = relative(dir, full).replaceAll('\\', '/')
        if (!pred || pred(full, ent.name, rel)) out.push(full)
      }
    }
  }
  out.sort(cmpCodeUnit)
  return out
}

function readLebU32(bytes, state) {
  let result = 0
  let shift = 0
  while (state.pos < bytes.length && shift < 35) {
    const b = bytes[state.pos++]
    result += (b & 0x7f) * 2 ** shift
    if ((b & 0x80) === 0) return result
    shift += 7
  }
  throw new Error('invalid LEB128 u32 in Wasm binary')
}

function readUtf8String(bytes, start, len) {
  return Buffer.from(bytes.buffer, bytes.byteOffset + start, len).toString('utf8')
}

/**
 * Parse the Wasm custom `"name"` section (id 0), subsection 1 (function names).
 * Returns a plain object mapping numeric function index (as key) -> name string.
 */
export function parseWasmNameSection(wasmBytes) {
  const bytes = wasmBytes instanceof Uint8Array ? wasmBytes : new Uint8Array(wasmBytes)
  const names = {}
  if (bytes.length < 8) return names
  if (bytes[0] !== 0x00 || bytes[1] !== 0x61 || bytes[2] !== 0x73 || bytes[3] !== 0x6d) {
    return names
  }
  const state = { pos: 8 }
  while (state.pos < bytes.length) {
    const sectionId = bytes[state.pos++]
    const sectionSize = readLebU32(bytes, state)
    const sectionEnd = state.pos + sectionSize
    if (sectionEnd > bytes.length) break
    if (sectionId === 0) {
      const nameLen = readLebU32(bytes, state)
      if (state.pos + nameLen > sectionEnd) break
      const customName = readUtf8String(bytes, state.pos, nameLen)
      state.pos += nameLen
      if (customName === 'name') {
        while (state.pos < sectionEnd) {
          const subId = bytes[state.pos++]
          const subSize = readLebU32(bytes, state)
          const subEnd = state.pos + subSize
          if (subEnd > sectionEnd) break
          if (subId === 1) {
            const count = readLebU32(bytes, state)
            for (let i = 0; i < count && state.pos < subEnd; i++) {
              const fnIdx = readLebU32(bytes, state)
              const fnNameLen = readLebU32(bytes, state)
              if (state.pos + fnNameLen > subEnd) break
              names[fnIdx] = readUtf8String(bytes, state.pos, fnNameLen)
              state.pos += fnNameLen
            }
          }
          state.pos = subEnd
        }
      }
    }
    state.pos = sectionEnd
  }
  return names
}

/**
 * Scan generatedDir/chunk_<N>/funcs*.mbt to extract Wasm index, Wasm name,
 * MoonBit function name, and `.mbt` file/line location.
 */
export function parseMbtChunkSources(generatedDir) {
  const byChunkFn = {}
  const files = walkFiles(
    generatedDir,
    (full) => /\/chunk_[^/]+\/funcs[^/]*\.mbt$/.test(full.replaceAll('\\', '/')),
  )
  for (const full of files) {
    const rel = relative(generatedDir, full).replaceAll('\\', '/')
    const chunkMatch = rel.match(/^(chunk_[^/]+)\//)
    const chunk = chunkMatch ? chunkMatch[1] : 'unknown'
    const text = readFileSync(full, 'utf8')
    const lines = text.split('\n')
    let pendingWasm = null
    let pendingSsa = null
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i]
      const cm = line.match(/^\/\/\s*wasm func #(\d+):?\s*(.*)$/)
      if (cm) {
        pendingWasm = {
          wasm_func_index: Number(cm[1]),
          wasm_name: cm[2].trim() || null,
        }
        continue
      }
      const sm = line.match(/^\/\/\s*ssa:\s*(\S+)/)
      if (sm) {
        pendingSsa = sm[1]
        continue
      }
      const fm = line.match(/^pub fn (f_\d+)\(/)
      if (fm) {
        const fnName = fm[1]
        const key = `${chunk}::${fnName}`
        byChunkFn[key] = {
          chunk,
          fn_name: fnName,
          ssa_name: pendingSsa ?? `${chunk}.${fnName}`,
          wasm_func_index: pendingWasm?.wasm_func_index ?? null,
          wasm_name: pendingWasm?.wasm_name ?? null,
          mbt_file: rel,
          mbt_line: i + 1,
        }
        pendingWasm = null
        pendingSsa = null
      }
    }
  }
  return byChunkFn
}

/**
 * Parse `rt.fn_sig_<S>[<slot>] = @chunk_NNN.f_M` from `boot/register.mbt`.
 */
export function parseRegisterMbt(regText) {
  const slotToChunkFn = {}
  const re = /rt\.(fn_sig_\d+)\[(\d+)\]\s*=\s*@(chunk_\d+)\.(f_\d+)/g
  let m
  while ((m = re.exec(regText)) !== null) {
    const key = `${m[1]}:${m[2]}`
    slotToChunkFn[key] = { sig: m[1], slot: Number(m[2]), chunk: m[3], fn_name: m[4] }
  }
  return slotToChunkFn
}

/**
 * Parse `w2m_meta.json` if available.
 */
export function parseWasmMeta(metaPath) {
  if (!metaPath || !existsSync(metaPath)) return null
  const raw = JSON.parse(readFileSync(metaPath, 'utf8'))
  const slotToChunkFn = {}
  if (Array.isArray(raw.chunkAssigns)) {
    for (const item of raw.chunkAssigns) {
      if (Array.isArray(item) && item.length >= 4) {
        const [sig, slot, chunk, fnName] = item
        slotToChunkFn[`${sig}:${slot}`] = {
          sig: String(sig),
          slot: Number(slot),
          chunk: String(chunk),
          fn_name: String(fnName),
        }
      }
    }
  }
  const exportsByName = raw.exportsFn && typeof raw.exportsFn === 'object' ? raw.exportsFn : {}
  const funcNames = raw.funcNames && typeof raw.funcNames === 'object' ? raw.funcNames : {}
  return { raw, slotToChunkFn, exportsByName, funcNames }
}

function skipStringLiteral(src, start) {
  const quote = src[start]
  let i = start + 1
  const n = src.length
  while (i < n) {
    const ch = src[i]
    if (ch === '\\') {
      i += 2
      continue
    }
    if (ch === quote) return i + 1
    i++
  }
  return n
}

function skipLineComment(src, start) {
  const nl = src.indexOf('\n', start + 2)
  return nl === -1 ? src.length : nl + 1
}

function skipBlockComment(src, start) {
  const end = src.indexOf('*/', start + 2)
  return end === -1 ? src.length : end + 2
}

function countNewlines(src, start, end) {
  let count = 0
  for (let i = start; i < end; i++) {
    if (src.charCodeAt(i) === 10) count++
  }
  return count
}

function findMatchingBrace(src, openIdx) {
  let depth = 0
  let i = openIdx
  const n = src.length
  while (i < n) {
    const ch = src[i]
    if (ch === '"' || ch === "'" || ch === '`') {
      i = skipStringLiteral(src, i)
      continue
    }
    if (ch === '/' && i + 1 < n) {
      if (src[i + 1] === '/') {
        i = skipLineComment(src, i)
        continue
      }
      if (src[i + 1] === '*') {
        i = skipBlockComment(src, i)
        continue
      }
    }
    if (ch === '{') depth++
    else if (ch === '}') {
      depth--
      if (depth === 0) return i
    }
    i++
  }
  return -1
}

function parseExportBindingsFromJs(jsCode) {
  const localToExported = {}
  const re = /\bexport\s*\{([^}]*)\}/g
  let m
  while ((m = re.exec(jsCode)) !== null) {
    const body = m[1]
    for (const part of body.split(',')) {
      const trimmed = part.trim()
      if (!trimmed) continue
      const asMatch = trimmed.match(/^([A-Za-z0-9_$]+)\s+as\s+([A-Za-z0-9_$]+)$/)
      if (asMatch) {
        localToExported[asMatch[1]] = asMatch[2]
      } else if (/^[A-Za-z0-9_$]+$/.test(trimmed)) {
        localToExported[trimmed] = trimmed
      }
    }
  }
  return localToExported
}

function parseFnSigRegsFromJs(jsCode) {
  const localToSlot = {}
  const re = /\brt\.(fn_sig_\d+)\[(\d+)\]\s*=\s*([A-Za-z0-9_$]+)/g
  let m
  while ((m = re.exec(jsCode)) !== null) {
    const sig = m[1]
    const slot = Number(m[2])
    const local = m[3]
    localToSlot[local] = { sig, slot, key: `${sig}:${slot}` }
  }
  return localToSlot
}

/**
 * Pure, side-effect-free parser for a single split or bundled ESM JS file.
 * Extracts function byte/line sizes and resolves minified local names via
 * `export { local as exported }` and `rt.fn_sig_S[slot] = local`.
 */
export function parseJsChunkSymbols(jsCode, chunkFile, { slotToChunkFn = null } = {}) {
  const entries = []
  const localToExported = parseExportBindingsFromJs(jsCode)
  const localToSlot = parseFnSigRegsFromJs(jsCode)
  const chunkBaseMatch = chunkFile.match(/(chunk_\d+)\.m?js$/)
  const chunkFromFile = chunkBaseMatch ? chunkBaseMatch[1] : null

  const fnRe = /(?:^|[\s;{}])function\s+([A-Za-z0-9_$]+)\s*\([^)]*\)\s*\{/g
  let m
  let lastOffset = 0
  let currentLine = 1
  while ((m = fnRe.exec(jsCode)) !== null) {
    const jsName = m[1]
    const openBrace = m.index + m[0].length - 1
    const fnStart = jsCode.indexOf('function', m.index)
    const closeBrace = findMatchingBrace(jsCode, openBrace)
    if (closeBrace === -1) continue
    currentLine += countNewlines(jsCode, lastOffset, fnStart)
    lastOffset = fnStart
    const endOffset = closeBrace + 1
    const bodyLines = countNewlines(jsCode, fnStart, endOffset) + 1
    const byteSize = Buffer.byteLength(jsCode.slice(fnStart, endOffset), 'utf8')

    const exportedName = localToExported[jsName] ?? null
    const slotInfo = localToSlot[jsName] ?? null
    const slotMapped = slotInfo && slotToChunkFn ? slotToChunkFn[slotInfo.key] ?? null : null

    let chunk = slotMapped?.chunk ?? chunkFromFile ?? null
    let fnName = slotMapped?.fn_name ?? null
    if (!fnName && exportedName && /^f_\d+$/.test(exportedName)) {
      fnName = exportedName
    }
    if (!fnName && /^f_\d+$/.test(jsName)) {
      fnName = jsName
    }
    // Check unminified MoonBit mangled name pattern
    if (!fnName) {
      const mangled = jsName.match(/(chunk_+\d+).*?(f_+\d+)/)
      if (mangled) {
        chunk = chunk ?? mangled[1].replace(/__+/g, '_')
        fnName = mangled[2].replace(/__+/g, '_')
      }
    }

    entries.push({
      chunk_file: chunkFile,
      js_name: jsName,
      exported_name: exportedName,
      sig: slotInfo?.sig ?? slotMapped?.sig ?? null,
      slot: slotInfo?.slot ?? slotMapped?.slot ?? null,
      chunk,
      fn_name: fnName,
      byte_size: byteSize,
      line_count: bodyLines,
      start_line: currentLine,
    })

    // Advance regex past the function body to avoid nesting confusion
    fnRe.lastIndex = endOffset
  }
  return entries
}

/**
 * Build a complete reverse symbol map without modifying any files on disk.
 */
export function buildSymbolMap({
  generatedDir = null,
  splitDir = null,
  wasmPath = null,
  metaPath = null,
} = {}) {
  const byChunkFn = generatedDir ? parseMbtChunkSources(generatedDir) : {}
  const resolvedMetaPath = metaPath ?? (generatedDir ? join(generatedDir, 'w2m_meta.json') : null)
  const meta = resolvedMetaPath && existsSync(resolvedMetaPath) ? parseWasmMeta(resolvedMetaPath) : null
  const slotToChunkFn = { ...(meta?.slotToChunkFn ?? {}) }

  if (generatedDir) {
    const regPath = join(generatedDir, 'boot', 'register.mbt')
    if (existsSync(regPath)) {
      const regMap = parseRegisterMbt(readFileSync(regPath, 'utf8'))
      for (const [k, v] of Object.entries(regMap)) {
        if (!slotToChunkFn[k]) slotToChunkFn[k] = v
      }
    }
  }

  let wasmNames = {}
  if (wasmPath && existsSync(wasmPath)) {
    wasmNames = parseWasmNameSection(readFileSync(wasmPath))
  }

  // Enrich MoonBit entries with Wasm name section entries if comment lacked name
  for (const entry of Object.values(byChunkFn)) {
    if (entry.wasm_func_index !== null) {
      if (!entry.wasm_name && wasmNames[entry.wasm_func_index]) {
        entry.wasm_name = wasmNames[entry.wasm_func_index]
      }
      if (!entry.wasm_name && meta?.funcNames?.[entry.wasm_func_index]) {
        entry.wasm_name = meta.funcNames[entry.wasm_func_index]
      }
    }
  }

  const byWasmIndex = {}
  for (const entry of Object.values(byChunkFn)) {
    if (entry.wasm_func_index !== null) {
      byWasmIndex[entry.wasm_func_index] = entry
    }
  }

  const byJsName = {}
  const byUrlJsName = {}
  const jsNameCounts = {}
  const jsEntries = []

  if (splitDir && existsSync(splitDir)) {
    const jsFiles = walkFiles(splitDir, (_full, name) => name.endsWith('.mjs') || name.endsWith('.js'))
    for (const full of jsFiles) {
      const rel = relative(splitDir, full).replaceAll('\\', '/')
      const code = readFileSync(full, 'utf8')
      const parsed = parseJsChunkSymbols(code, rel, { slotToChunkFn })
      for (const je of parsed) {
        const chunkFnKey = je.chunk && je.fn_name ? `${je.chunk}::${je.fn_name}` : null
        const mbt = chunkFnKey ? byChunkFn[chunkFnKey] ?? null : null
        const merged = {
          js_name: je.js_name,
          exported_name: je.exported_name,
          chunk_file: je.chunk_file,
          byte_size: je.byte_size,
          line_count: je.line_count,
          start_line: je.start_line,
          sig: je.sig,
          slot: je.slot,
          chunk: je.chunk ?? mbt?.chunk ?? null,
          fn_name: je.fn_name ?? mbt?.fn_name ?? null,
          ssa_name: mbt?.ssa_name ?? (je.chunk && je.fn_name ? `${je.chunk}.${je.fn_name}` : null),
          wasm_func_index: mbt?.wasm_func_index ?? null,
          wasm_name: mbt?.wasm_name ?? (mbt?.wasm_func_index !== null && mbt?.wasm_func_index !== undefined ? wasmNames[mbt.wasm_func_index] ?? null : null),
          mbt_file: mbt?.mbt_file ?? null,
          mbt_line: mbt?.mbt_line ?? null,
        }
        jsEntries.push(merged)
        byUrlJsName[`${rel}::${je.js_name}`] = merged
        byUrlJsName[`${basename(rel)}::${je.js_name}`] = merged
        jsNameCounts[je.js_name] = (jsNameCounts[je.js_name] ?? 0) + 1
        if (jsNameCounts[je.js_name] === 1) {
          byJsName[je.js_name] = merged
        } else {
          // Ambiguous bare short name across multiple split chunks — require URL scoping
          delete byJsName[je.js_name]
        }
        if (chunkFnKey && mbt) {
          byChunkFn[chunkFnKey] = {
            ...mbt,
            js_name: je.js_name,
            chunk_file: je.chunk_file,
            byte_size: je.byte_size,
            line_count: je.line_count,
            start_line: je.start_line,
          }
          if (merged.wasm_func_index !== null) {
            byWasmIndex[merged.wasm_func_index] = byChunkFn[chunkFnKey]
          }
        }
      }
    }
  }

  return {
    schema: SYMBOL_MAP_SCHEMA,
    stats: {
      mbt_functions: Object.keys(byChunkFn).length,
      js_functions: jsEntries.length,
      wasm_names: Object.keys(wasmNames).length,
      slot_mappings: Object.keys(slotToChunkFn).length,
    },
    by_chunk_fn: byChunkFn,
    by_js_name: byJsName,
    by_url_js_name: byUrlJsName,
    by_wasm_index: byWasmIndex,
    by_slot: slotToChunkFn,
    wasm_names: wasmNames,
    functions: jsEntries,
  }
}

/**
 * Resolve a V8 callFrame (`functionName`, `url`) or Wasm function index against
 * a symbol map returned by `buildSymbolMap`.
 */
export function resolveSymbol(
  symbolMap,
  {
    functionName = '',
    url = '',
    chunkUrl = '',
    scriptId = null,
    generatedLine = null,
    generatedColumn = null,
    line = null,
    column = null,
    wasmFuncIndex = null,
  } = {},
) {
  if (!symbolMap) return null
  const fn = String(functionName ?? '')
  const u = String(url ?? '')
  const base = u ? basename(u.replace(/^file:\/\//, '')) : ''

  // 1. Exact URL-qualified JS name (handles minified `$aZ`, `$cZ` across split chunks)
  if (base && fn && symbolMap.by_url_js_name?.[`${base}::${fn}`]) {
    return symbolMap.by_url_js_name[`${base}::${fn}`]
  }
  // 2. Relative path match in URL
  if (u && fn && symbolMap.by_url_js_name) {
    const normUrl = u.replaceAll('\\', '/')
    for (const [key, val] of Object.entries(symbolMap.by_url_js_name)) {
      if (key.endsWith(`::${fn}`)) {
        const filePart = key.slice(0, key.length - fn.length - 2)
        if (normUrl === filePart || normUrl.endsWith('/' + filePart)) return val
      }
    }
  }
  // 3. NEVER identify by bare minified identifier alone without chunkUrl/scriptId/location/wasmFuncIndex.
  const effUrl = String(chunkUrl || url || '')
  const effLine = generatedLine ?? line
  const effCol = generatedColumn ?? column
  if (scriptId != null && symbolMap.script_id_to_url?.[String(scriptId)]) {
    const mappedUrl = symbolMap.script_id_to_url[String(scriptId)]
    if (effUrl && !effUrl.endsWith(mappedUrl) && !mappedUrl.endsWith(basename(effUrl.replace(/^file:\/\//, '')))) {
      return {
        match_status: 'unknown',
        status: 'unknown',
        ambiguous: false,
        reason: 'script_id_url_mismatch',
        wasm_func_index: null,
        wasm_name: null,
      }
    }
  }
  const urlForLookup = effUrl || (scriptId != null ? symbolMap.script_id_to_url?.[String(scriptId)] || '' : '')
  const baseForLookup = urlForLookup ? basename(urlForLookup.replace(/^file:\/\//, '')) : ''
  // Check duplicate/ambiguous candidates in chunk when registered
  if (baseForLookup && fn && Array.isArray(symbolMap.candidates_by_url_js_name?.[`${baseForLookup}::${fn}`])) {
    const cands = symbolMap.candidates_by_url_js_name[`${baseForLookup}::${fn}`]
    if (cands.length > 1) {
      if (effLine != null) {
        const byLoc = cands.filter(
          (c) => c.generated_line === effLine && (effCol == null || c.generated_column == null || c.generated_column === effCol),
        )
        if (byLoc.length === 1) return { ...byLoc[0], match_status: 'resolved', status: 'resolved', ambiguous: false }
      }
      return {
        match_status: 'unknown',
        status: 'unknown',
        ambiguous: true,
        reason: 'ambiguous_duplicate_name',
        candidate_count: cands.length,
        wasm_func_index: null,
        wasm_name: null,
      }
    }
  }
  // Anonymous function resolution requires location (chunkUrl/scriptId + generatedLine)
  if (!fn && baseForLookup && Array.isArray(symbolMap.anonymous_by_url?.[baseForLookup])) {
    const anons = symbolMap.anonymous_by_url[baseForLookup]
    if (effLine != null) {
      const byLoc = anons.filter(
        (c) => c.generated_line === effLine && (effCol == null || c.generated_column == null || c.generated_column === effCol),
      )
      if (byLoc.length === 1) return { ...byLoc[0], match_status: 'resolved', status: 'resolved', ambiguous: false }
    }
    return {
      match_status: 'unknown',
      status: 'unknown',
      ambiguous: anons.length > 1,
      reason: 'anonymous_requires_location',
      wasm_func_index: null,
      wasm_name: null,
    }
  }
  if (!urlForLookup && scriptId == null && wasmFuncIndex == null && fn && !/(chunk_+\d+).*?(f_+\d+)/.test(fn)) {
    return {
      match_status: 'unknown',
      status: 'unknown',
      ambiguous: false,
      reason: 'insufficient_qualifiers',
      wasm_func_index: null,
      wasm_name: null,
    }
  }
  // 4. Unminified MoonBit mangled name: e.g. `_M0FP34test7hashmix10chunk__0004f__0`
  //    (length-prefixed: `10` + `chunk__000` + `4` + `f__0`)
  const lenPrefixed = fn.match(/(\d+)(chunk_+\d+)(\d+)(f_+\d+)/)
  if (lenPrefixed) {
    const chunkLen = Number(lenPrefixed[1])
    const chunkRaw = lenPrefixed[2]
    // If the regex grabbed the first digit(s) of the fn length prefix, slice to exact length
    let chunk = chunkRaw.replace(/__+/g, '_')
    let fnName = lenPrefixed[4].replace(/__+/g, '_')
    if (chunkLen > 0 && chunkRaw.length > chunkLen) {
      chunk = chunkRaw.slice(0, chunkLen).replace(/__+/g, '_')
    }
    if (symbolMap.by_chunk_fn?.[`${chunk}::${fnName}`]) {
      return symbolMap.by_chunk_fn[`${chunk}::${fnName}`]
    }
  }
  const mangled = fn.match(/(chunk_+\d+).*?(f_+\d+)/)
  if (mangled) {
    const chunk = mangled[1].replace(/__+/g, '_')
    const name = mangled[2].replace(/__+/g, '_')
    if (symbolMap.by_chunk_fn?.[`${chunk}::${name}`]) {
      return symbolMap.by_chunk_fn[`${chunk}::${name}`]
    }
  }
  // Fallback when trailing digit of `chunk__000` absorbed the single-digit fn length prefix `4`
  const mangledTrim = fn.match(/(chunk_+\d+)\d(f_+\d+)/)
  if (mangledTrim) {
    const chunk = mangledTrim[1].replace(/__+/g, '_')
    const name = mangledTrim[2].replace(/__+/g, '_')
    if (symbolMap.by_chunk_fn?.[`${chunk}::${name}`]) {
      return symbolMap.by_chunk_fn[`${chunk}::${name}`]
    }
  }
  // 5. Simple `f_123` + URL chunk
  const simpleFn = fn.match(/^(f_\d+)$/)
  const urlChunk = u.match(/(chunk_\d+)\.m?js/)
  if (simpleFn && urlChunk && symbolMap.by_chunk_fn?.[`${urlChunk[1]}::${simpleFn[1]}`]) {
    return symbolMap.by_chunk_fn[`${urlChunk[1]}::${simpleFn[1]}`]
  }
  // 6. Direct Wasm function index
  if (wasmFuncIndex !== null && wasmFuncIndex !== undefined && symbolMap.by_wasm_index?.[wasmFuncIndex]) {
    return symbolMap.by_wasm_index[wasmFuncIndex]
  }
  return null
}

function main() {
  const argv = process.argv.slice(2)
  let generatedDir = null
  let splitDir = null
  let wasmPath = null
  let metaPath = null
  let outPath = null
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === '--generated') generatedDir = resolve(argv[++i])
    else if (a === '--split') splitDir = resolve(argv[++i])
    else if (a === '--wasm') wasmPath = resolve(argv[++i])
    else if (a === '--meta') metaPath = resolve(argv[++i])
    else if (a === '--out') outPath = resolve(argv[++i])
    else throw new Error(`unknown option: ${a}`)
  }
  const map = buildSymbolMap({ generatedDir, splitDir, wasmPath, metaPath })
  const json = JSON.stringify(map, null, 2) + '\n'
  if (outPath) writeFileSync(outPath, json, 'utf8')
  else process.stdout.write(json)
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  main()
}
