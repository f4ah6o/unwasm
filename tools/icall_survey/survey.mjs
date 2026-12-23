#!/usr/bin/env node
// Step 0 survey: call_indirect candidate distribution + table immutability.
//
// Dependency-free Wasm binary scanner. It decodes section structure, active
// element segments, function types and instruction immediates far enough to
// locate every table.* / call_indirect / call / ref.func instruction. It is a
// survey tool, not a validator: malformed modules are rejected by throwing.
//
// Usage:
//   node tools/icall_survey/survey.mjs [--detail] [--out DIR] <file.wasm>...
//
// Output: one JSON document on stdout (summary per binary + aggregate).
// With --detail each call_indirect site is included. With --out DIR a JSON
// file per binary and aggregate.json are written there.

import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { basename } from 'node:path'

class Reader {
  constructor(buf, pos = 0, end = buf.length) {
    this.buf = buf
    this.pos = pos
    this.end = end
  }
  eof() { return this.pos >= this.end }
  u8() {
    if (this.pos >= this.end) throw new Error(`unexpected EOF at ${this.pos}`)
    return this.buf[this.pos++]
  }
  skip(n) { this.pos += n; if (this.pos > this.end) throw new Error('skip past end') }
  u32leb() {
    let result = 0, shift = 0
    for (;;) {
      const b = this.u8()
      result += (b & 0x7f) * 2 ** shift
      if ((b & 0x80) === 0) return result
      shift += 7
      if (shift > 63) throw new Error('uleb too long')
    }
  }
  s32leb() {
    let result = 0, shift = 0, b
    do {
      b = this.u8()
      result |= (b & 0x7f) << shift
      shift += 7
    } while (b & 0x80)
    if (shift < 32 && (b & 0x40)) result |= ~0 << shift
    return result
  }
  slebSkip() {
    let b
    do { b = this.u8() } while (b & 0x80)
  }
  name() {
    const n = this.u32leb()
    const s = this.buf.subarray(this.pos, this.pos + n).toString('utf8')
    this.skip(n)
    return s
  }
}

function readValtype(r) {
  const b = r.u8()
  if (b === 0x63 || b === 0x64) {
    // ref null/ref ht
    const ht = readHeaptype(r)
    return `${b === 0x63 ? 'ref.null' : 'ref'} ${ht}`
  }
  return b.toString(16).padStart(2, '0')
}

function readHeaptype(r) {
  const save = r.pos
  const b = r.buf[r.pos]
  // Abstract heap types are single-byte negative s33 values (0x69..0x74).
  if (b >= 0x69 && b <= 0x74) { r.pos++; return b.toString(16).padStart(2, '0') }
  r.pos = save
  return String(readS33(r))
}

function readS33(r) {
  let result = 0, shift = 0, b
  do {
    b = r.u8()
    result |= (b & 0x7f) << shift
    shift += 7
  } while (b & 0x80)
  if (shift < 33 && (b & 0x40)) result |= ~0 << shift
  return result
}

function readLimits(r) {
  const flags = r.u32leb()
  const min = r.u32leb()
  let max = null
  if (flags & 1) max = r.u32leb()
  // flags bit 2 = shared, bit 3 = memory64: no extra fields.
  return { flags, min, max }
}

function readTabletype(r) {
  const reftype = readValtype(r)
  const limits = readLimits(r)
  return { reftype, ...limits }
}

function readBlocktype(r) {
  const save = r.pos
  const b = r.u8()
  if (b === 0x40) return 'empty'
  if (b === 0x7f || b === 0x7e || b === 0x7d || b === 0x7c || b === 0x7b || b === 0x70 || b === 0x6f) return b.toString(16)
  r.pos = save
  return readS33(r)
}

function readMemarg(r) {
  const align = r.u32leb()
  // memory64 / multi-memory: offset is still an unsigned LEB (possibly 64-bit).
  const offset = r.u32leb()
  return { align, offset }
}

function readConstExpr(r) {
  // Returns the constant i32 value if statically known, else null.
  let value = null
  let known = true
  for (;;) {
    const op = r.u8()
    if (op === 0x0b) break
    switch (op) {
      case 0x41: value = r.s32leb() | 0; break
      case 0x42: r.slebSkip(); known = false; break
      case 0x43: r.skip(4); known = false; break
      case 0x44: r.skip(8); known = false; break
      case 0x23: r.u32leb(); known = false; break
      case 0xd0: readHeaptype(r); known = false; break
      case 0xd2: { const f = r.u32leb(); value = { func: f }; break }
      case 0xfd: { const sub = r.u32leb(); if (sub === 0x0c) r.skip(16); else if (sub >= 0x00 && sub <= 0x0b) readMemarg(r); else throw new Error(`unsupported SIMD const-expr opcode 0x${sub.toString(16)}`); known = false; break }
      case 0x6a: case 0x6b: case 0x6c: case 0x6d: case 0x6e: case 0x6f: case 0x70:
      case 0x71: case 0x72: case 0x73: case 0x74: case 0x75: case 0x76: case 0x77:
      case 0x78: case 0x79: case 0x7a: case 0x7b: case 0x7c: case 0x7d: case 0x7e:
      case 0x7f: case 0x80: case 0x81: case 0x82: case 0x83: case 0x84: case 0x85:
      case 0x86: case 0x87: case 0x88: case 0x89: case 0x8a: case 0x8b: case 0x8c:
      case 0x8d: case 0x8e: case 0x8f: case 0x90: case 0x91: case 0x92: case 0x93:
      case 0x94: case 0x95: case 0x96: case 0x97: case 0x98: case 0x99: case 0x9a:
      case 0x9b: case 0x9c: case 0x9d: case 0x9e: case 0x9f: case 0xa0: case 0xa1:
      case 0xa2: case 0xa3: case 0xa4: case 0xa5: case 0xa6: case 0xa7: case 0xa8:
      case 0xa9: case 0xaa: case 0xab: case 0xac: case 0xad: case 0xae: case 0xaf:
      case 0xb0: case 0xb1: case 0xb2: case 0xb3: case 0xb4: case 0xb5: case 0xb6:
      case 0xb7: case 0xb8: case 0xb9: case 0xba: case 0xbb: case 0xbc: case 0xbd:
      case 0xbe: case 0xbf: case 0xc0: case 0xc1: case 0xc2: case 0xc3: case 0xc4:
        known = false; break
      default:
        throw new Error(`unsupported opcode 0x${op.toString(16)} in const expr at ${r.pos - 1}`)
    }
  }
  return known ? value : null
}

function readElemSection(r, mod) {
  const count = r.u32leb()
  mod.elemSegments = []
  for (let s = 0; s < count; s++) {
    const flags = r.u32leb()
    let table = null, offset = null, funcs = [], mode
    switch (flags) {
      case 0:
      case 4: {
        mode = 'active'; table = 0; offset = readConstExpr(r)
        if (flags === 0) { funcs = readFuncIdxVec(r) }
        else funcs = readExprVec(r)
        break
      }
      case 2:
      case 6: {
        mode = 'active'; table = r.u32leb(); offset = readConstExpr(r)
        if (flags === 2) { const kind = r.u8(); if (kind !== 0) throw new Error('bad elemkind'); funcs = readFuncIdxVec(r) }
        else { readValtype(r); funcs = readExprVec(r) }
        break
      }
      case 1:
      case 5: {
        mode = 'passive'
        if (flags === 1) { r.u8(); funcs = readFuncIdxVec(r) }
        else { readValtype(r); funcs = readExprVec(r) }
        break
      }
      case 3:
      case 7: {
        mode = 'declarative'
        if (flags === 3) { r.u8(); funcs = readFuncIdxVec(r) }
        else { readValtype(r); funcs = readExprVec(r) }
        break
      }
      default:
        throw new Error(`unsupported elem segment flags ${flags}`)
    }
    mod.elemSegments.push({ index: s, mode, table, offset, funcs })
  }
}

function readFuncIdxVec(r) {
  const n = r.u32leb(), out = []
  for (let i = 0; i < n; i++) out.push(r.u32leb())
  return out
}

function readExprVec(r) {
  const n = r.u32leb(), out = []
  for (let i = 0; i < n; i++) {
    const v = readConstExpr(r)
    out.push(v !== null && typeof v === 'object' && 'func' in v ? v.func : null)
  }
  return out
}

// Scan one function body. Records into `info`.
function scanBody(r, info, funcIndex) {
  const localGroups = r.u32leb()
  for (let i = 0; i < localGroups; i++) { r.u32leb(); readValtype(r) }
  const record = (kind, table) => {
    const key = `t${table}`
    info.tableOps[kind] ??= {}
    info.tableOps[kind][key] = (info.tableOps[kind][key] ?? 0) + 1
    if (kind === 'copy') {
      // table.copy dst src: dst is written, src only read.
      info.tableOps.copySrc ??= {}
      info.tableOps.copySrc[key] = (info.tableOps.copySrc[key] ?? 0) + 1
    }
  }
  while (!r.eof()) {
    const at = r.pos
    const op = r.u8()
    switch (op) {
      case 0x00: case 0x01: case 0x05: case 0x0a: case 0x0b: case 0x0f: case 0x19: case 0x1a: case 0x1b:
      case 0xd1: case 0xd3: case 0xd4:
        break
      case 0x02: case 0x03: case 0x04: case 0x06:
        readBlocktype(r); break
      case 0x07: case 0x08: r.u32leb(); break // catch / throw tagidx
      case 0x09: case 0x0c: case 0x0d: case 0x18: case 0xd5: case 0xd6:
        r.u32leb(); break // rethrow/br/br_if/delegate/br_on_null/br_on_non_null labelidx
      case 0x0e: { const n = r.u32leb(); for (let i = 0; i <= n; i++) r.u32leb(); break }
      case 0x10: case 0x12: {
        const f = r.u32leb()
        info.directCalls.add(f)
        break
      }
      case 0x11: case 0x13: {
        const typeIndex = r.u32leb()
        const tableIndex = r.u32leb()
        info.icalls.push({ funcIndex, typeIndex, tableIndex, tail: op === 0x13 })
        break
      }
      case 0x14: case 0x15: r.u32leb(); break // call_ref / return_call_ref typeidx
      case 0x1c: { const n = r.u32leb(); for (let i = 0; i < n; i++) readValtype(r); break }
      case 0x1f: { // try_table blocktype vec(catch)
        readBlocktype(r)
        const n = r.u32leb()
        for (let i = 0; i < n; i++) {
          const kind = r.u8()
          if (kind === 0 || kind === 1) r.u32leb()
          r.u32leb()
        }
        break
      }
      case 0x20: case 0x21: case 0x22: case 0x23: case 0x24: r.u32leb(); break
      case 0x25: record('get', r.u32leb()); break
      case 0x26: record('set', r.u32leb()); break
      case 0x28: case 0x29: case 0x2a: case 0x2b: case 0x2c: case 0x2d: case 0x2e:
      case 0x2f: case 0x30: case 0x31: case 0x32: case 0x33: case 0x34: case 0x35:
      case 0x36: case 0x37: case 0x38: case 0x39: case 0x3a: case 0x3b: case 0x3c:
      case 0x3d: case 0x3e:
        readMemarg(r); break
      case 0x3f: case 0x40: r.u32leb(); break // memory.size / grow memidx
      case 0x41: r.s32leb(); break
      case 0x42: r.slebSkip(); break
      case 0x43: r.skip(4); break
      case 0x44: r.skip(8); break
      case 0xd0: readHeaptype(r); break
      case 0xd2: info.refFuncs.add(r.u32leb()); break
      case 0xfc: {
        const sub = r.u32leb()
        switch (sub) {
          case 0: case 1: case 2: case 3: case 4: case 5: case 6: case 7: break
          case 8: r.u32leb(); r.u32leb(); break
          case 9: r.u32leb(); break
          case 10: r.u32leb(); r.u32leb(); break
          case 11: r.u32leb(); break
          case 12: { const elem = r.u32leb(); const table = r.u32leb(); record('init', table); break }
          case 13: r.u32leb(); break // elem.drop
          case 14: { const dst = r.u32leb(); const src = r.u32leb(); record('copy', dst); record('copySrc', src); break }
          case 15: record('grow', r.u32leb()); break
          case 16: record('size', r.u32leb()); break
          case 17: record('fill', r.u32leb()); break
          default: throw new Error(`unsupported 0xfc subopcode ${sub} in func ${funcIndex} at ${at}`)
        }
        break
      }
      case 0xfd: {
        const sub = r.u32leb()
        if (sub <= 0x0b || sub === 0x5c || sub === 0x5d) readMemarg(r)
        else if (sub === 0x0c || sub === 0x0d) r.skip(16)
        else if ((sub >= 0x15 && sub <= 0x22)) r.skip(1)
        else if (sub >= 0x54 && sub <= 0x5b) { readMemarg(r); r.skip(1) }
        // all other SIMD / relaxed SIMD ops have no immediates
        break
      }
      case 0xfe: {
        const sub = r.u32leb()
        if (sub <= 0x02 || (sub >= 0x10 && sub <= 0x4e)) readMemarg(r)
        else if (sub === 0x03) r.skip(1)
        else throw new Error(`unsupported 0xfe subopcode 0x${sub.toString(16)} in func ${funcIndex} at ${at}`)
        break
      }
      default:
        if (op >= 0x45 && op <= 0xc4) break
        throw new Error(`unsupported opcode 0x${op.toString(16)} in func ${funcIndex} at ${at}`)
    }
  }
}

export function analyze(buf) {
  const r = new Reader(buf)
  const magic = r.buf.subarray(0, 4).toString('hex')
  if (magic !== '0061736d') throw new Error('not a wasm binary')
  r.skip(8)
  const mod = {
    types: [], imports: [], funcTypes: [], tables: [], exports: [], start: null,
    elemSegments: [], bodies: [], importedFuncs: 0, importedTables: 0,
  }
  const importedTableList = []
  let codeCount = 0
  while (!r.eof()) {
    const id = r.u8()
    const size = r.u32leb()
    const end = r.pos + size
    const sr = new Reader(buf, r.pos, end)
    switch (id) {
      case 0: sr.pos = end; break // custom
      case 1: {
        const n = sr.u32leb()
        for (let i = 0; i < n; i++) {
          const form = sr.u8()
          if (form !== 0x60) throw new Error(`unsupported type form 0x${form.toString(16)} at type ${i}`)
          const np = sr.u32leb(), params = []
          for (let j = 0; j < np; j++) params.push(readValtype(sr))
          const nr = sr.u32leb(), results = []
          for (let j = 0; j < nr; j++) results.push(readValtype(sr))
          mod.types.push({ params, results, key: `(${params.join(',')})->(${results.join(',')})` })
        }
        break
      }
      case 2: {
        const n = sr.u32leb()
        for (let i = 0; i < n; i++) {
          const module = sr.name(), name = sr.name(), kind = sr.u8()
          const imp = { module, name, kind }
          if (kind === 0) { imp.typeIndex = sr.u32leb(); mod.importedFuncs++; mod.funcTypes.push(imp.typeIndex) }
          else if (kind === 1) { imp.table = readTabletype(sr); mod.importedTables++; importedTableList.push(imp.table) }
          else if (kind === 2) readLimits(sr)
          else if (kind === 3) { readValtype(sr); sr.u8() }
          else if (kind === 4) { sr.u8(); sr.u32leb() }
          else throw new Error(`unknown import kind ${kind}`)
          mod.imports.push(imp)
        }
        break
      }
      case 3: {
        const n = sr.u32leb()
        for (let i = 0; i < n; i++) mod.funcTypes.push(sr.u32leb())
        break
      }
      case 4: {
        const n = sr.u32leb()
        for (let i = 0; i < n; i++) mod.tables.push(readTabletype(sr))
        break
      }
      case 5: { const n = sr.u32leb(); for (let i = 0; i < n; i++) readLimits(sr); break }
      case 6: { const n = sr.u32leb(); for (let i = 0; i < n; i++) { readValtype(sr); sr.u8(); readConstExpr(sr) } break }
      case 7: {
        const n = sr.u32leb()
        for (let i = 0; i < n; i++) {
          const name = sr.name(), kind = sr.u8(), index = sr.u32leb()
          mod.exports.push({ name, kind, index })
        }
        break
      }
      case 8: mod.start = sr.u32leb(); break
      case 9: readElemSection(sr, mod); break
      case 10: {
        const n = sr.u32leb()
        for (let i = 0; i < n; i++) {
          const bodySize = sr.u32leb()
          mod.bodies.push({ start: sr.pos, end: sr.pos + bodySize })
          sr.skip(bodySize)
        }
        codeCount = n
        break
      }
      case 11: sr.pos = end; break // data section: not needed
      case 12: sr.u32leb(); break // datacount
      case 13: { const n = sr.u32leb(); for (let i = 0; i < n; i++) { sr.u8(); sr.u32leb() } break } // tag section
      default: throw new Error(`unsupported section id ${id} at ${r.pos - 1}`)
    }
    if (sr.pos !== end) throw new Error(`section ${id} size mismatch: parsed ${sr.pos} expected ${end}`)
    r.pos = end
  }
  if (codeCount !== mod.bodies.length) throw new Error('function/code count mismatch')

  const importedFuncs = mod.importedFuncs
  const allTables = [...importedTableList.map((t, i) => ({ index: i, imported: true, ...t })),
    ...mod.tables.map((t, i) => ({ index: importedTableList.length + i, imported: false, ...t }))]

  const info = {
    icalls: [], tableOps: {}, directCalls: new Set(), refFuncs: new Set(),
  }
  // Per-function direct call / ref.func edges for reachability.
  const funcEdges = Array.from({ length: mod.funcTypes.length }, () => ({ calls: [], refs: [] }))
  for (let i = 0; i < mod.bodies.length; i++) {
    const b = mod.bodies[i]
    const fr = new Reader(buf, b.start, b.end)
    const before = info.icalls.length
    scanBody(fr, info, importedFuncs + i)
    if (fr.pos !== b.end) throw new Error(`body ${i} did not end on boundary`)
    // Collect edges only for this function.
    funcEdges[importedFuncs + i] = { calls: [...info.directCalls], refs: [...info.refFuncs] }
    info.directCalls.clear(); info.refFuncs.clear()
    void before
  }

  // Reachability from exports, start, all elem-segment functions, and ref.func.
  const roots = new Set()
  for (const e of mod.exports) if (e.kind === 0) roots.add(e.index)
  if (mod.start !== null) roots.add(mod.start)
  for (const seg of mod.elemSegments) for (const f of seg.funcs) if (f !== null) roots.add(f)
  const reachable = new Set()
  const stack = [...roots]
  while (stack.length) {
    const f = stack.pop()
    if (reachable.has(f)) continue
    reachable.add(f)
    const e = funcEdges[f]
    if (!e) continue
    for (const c of e.calls) if (!reachable.has(c)) stack.push(c)
    for (const c of e.refs) if (!reachable.has(c)) stack.push(c)
  }
  for (let i = 0; i < importedFuncs; i++) reachable.add(i)

  // Re-scan bodies for reachable-only table mutations by per-function ops.
  const perFuncOps = []
  for (let i = 0; i < mod.bodies.length; i++) {
    const b = mod.bodies[i]
    const fr = new Reader(buf, b.start, b.end)
    const local = { icalls: [], tableOps: {}, directCalls: new Set(), refFuncs: new Set() }
    scanBody(fr, local, importedFuncs + i)
    perFuncOps.push(local.tableOps)
  }

  const allOps = {}, reachableOps = {}
  const addOps = (dst, src) => {
    for (const [kind, perTable] of Object.entries(src)) {
      if (kind === 'copySrc') continue
      dst[kind] ??= {}
      for (const [t, n] of Object.entries(perTable)) dst[kind][t] = (dst[kind][t] ?? 0) + n
    }
  }
  for (let i = 0; i < perFuncOps.length; i++) {
    addOps(allOps, perFuncOps[i])
    if (reachable.has(importedFuncs + i)) addOps(reachableOps, perFuncOps[i])
  }

  // Active element segments => static table slots. Later segments overwrite.
  const staticSlots = new Map() // tableIndex -> Map(slot -> funcIndex)
  for (const seg of mod.elemSegments) {
    if (seg.mode !== 'active') continue
    const m = staticSlots.get(seg.table) ?? new Map()
    if (typeof seg.offset === 'number') {
      for (let j = 0; j < seg.funcs.length; j++) {
        if (seg.funcs[j] !== null) m.set(seg.offset + j, seg.funcs[j])
        else m.delete(seg.offset + j)
      }
    }
    staticSlots.set(seg.table, m)
  }

  const funcTypeKey = (f) => {
    const ti = mod.funcTypes[f]
    if (ti === undefined) return null
    return mod.types[ti]?.key ?? null
  }

  const tables = allTables.map((t) => {
    const key = `t${t.index}`
    const ops = {}
    for (const kind of ['set', 'grow', 'copy', 'init', 'fill', 'get', 'size']) {
      ops[kind] = { all: allOps[kind]?.[key] ?? 0, reachable: reachableOps[kind]?.[key] ?? 0 }
    }
    ops.copyRead = { all: allOps.copySrc?.[key] ?? 0, reachable: reachableOps.copySrc?.[key] ?? 0 }
    const writesAll = ops.set.all + ops.grow.all + ops.copy.all + ops.init.all + ops.fill.all
    const writesReachable = ops.set.reachable + ops.grow.reachable + ops.copy.reachable + ops.init.reachable + ops.fill.reachable
    const exportNames = mod.exports.filter((e) => e.kind === 1 && e.index === t.index).map((e) => e.name)
    return {
      index: t.index, imported: t.imported, exported: exportNames.length > 0, exportNames, reftype: t.reftype, min: t.min, max: t.max,
      activeElemSegments: mod.elemSegments.filter((s) => s.mode === 'active' && s.table === t.index).length,
      staticSlots: staticSlots.get(t.index)?.size ?? 0,
      tableOps: ops,
      writesAll, writesReachable,
      staticallyImmutable: writesAll === 0 && !t.imported,
      immutableIfReachableOnly: writesReachable === 0 && !t.imported,
      // Soundness for static promotion: module code never writes the table and
      // the host cannot reach the table object through import/export.
      hostSealed: writesAll === 0 && !t.imported && exportNames.length === 0,
    }
  })

  // call_indirect candidate distribution.
  const bucket = (n) => (n === 0 ? '0' : n === 1 ? '1' : n <= 4 ? '2-4' : '5+')
  const buckets = { '0': 0, '1': 0, '2-4': 0, '5+': 0 }
  const bucketsByTable = {}
  const icalls = info.icalls.map((ic) => {
    const expected = mod.types[ic.typeIndex]?.key ?? null
    const slots = staticSlots.get(ic.tableIndex) ?? new Map()
    let candidates = 0
    for (const f of slots.values()) if (funcTypeKey(f) === expected) candidates++
    const b = bucket(candidates)
    buckets[b]++
    bucketsByTable[`t${ic.tableIndex}`] ??= { '0': 0, '1': 0, '2-4': 0, '5+': 0 }
    bucketsByTable[`t${ic.tableIndex}`][b]++
    return { ...ic, expectedType: expected, candidates, staticSlotsOnTable: slots.size, bucket: b }
  })

  const summary = {
    file: null,
    bytes: buf.length,
    sha256: createHash('sha256').update(buf).digest('hex'),
    features: {
      types: mod.types.length,
      importedFunctions: importedFuncs,
      definedFunctions: mod.bodies.length,
      importedTables: mod.importedTables,
      definedTables: mod.tables.length,
      elemSegments: mod.elemSegments.length,
      activeElemSegments: mod.elemSegments.filter((s) => s.mode === 'active').length,
      passiveElemSegments: mod.elemSegments.filter((s) => s.mode === 'passive').length,
      declarativeElemSegments: mod.elemSegments.filter((s) => s.mode === 'declarative').length,
      exports: mod.exports.length,
      startFunction: mod.start,
    },
    reachability: { roots: roots.size, reachableDefinedFunctions: [...reachable].filter((f) => f >= importedFuncs).length },
    tables,
    tableWrites: {
      all: {
        set: sumOps(allOps.set), grow: sumOps(allOps.grow), copy: sumOps(allOps.copy),
        init: sumOps(allOps.init), fill: sumOps(allOps.fill),
      },
      reachable: {
        set: sumOps(reachableOps.set), grow: sumOps(reachableOps.grow), copy: sumOps(reachableOps.copy),
        init: sumOps(reachableOps.init), fill: sumOps(reachableOps.fill),
      },
      anyAll: sumOps(allOps.set) + sumOps(allOps.grow) + sumOps(allOps.copy) + sumOps(allOps.init) + sumOps(allOps.fill),
      anyReachable: sumOps(reachableOps.set) + sumOps(reachableOps.grow) + sumOps(reachableOps.copy) + sumOps(reachableOps.init) + sumOps(reachableOps.fill),
    },
    callIndirect: {
      total: icalls.length,
      returnCallIndirect: icalls.filter((i) => i.tail).length,
      byTable: tally(icalls.map((i) => `t${i.tableIndex}`)),
      byTypeIndex: tally(icalls.map((i) => i.typeIndex)),
      buckets,
      bucketsByTable,
      maxCandidates: icalls.reduce((m, i) => Math.max(m, i.candidates), 0),
      distinctTypeIndices: new Set(icalls.map((i) => i.typeIndex)).size,
    },
    allTablesImportedOrMutable: tables.some((t) => t.imported || t.writesAll > 0),
    _icalls: icalls,
  }
  return { summary, icalls, mod }
}

function sumOps(perTable) {
  if (!perTable) return 0
  return Object.values(perTable).reduce((a, b) => a + b, 0)
}
function tally(arr) {
  const out = {}
  for (const x of arr) out[x] = (out[x] ?? 0) + 1
  return out
}

function main() {
  const args = process.argv.slice(2)
  let detail = false, outDir = null
  const files = []
  for (let i = 0; i < args.length; i++) {
    if (args[i] === '--detail') detail = true
    else if (args[i] === '--out') outDir = args[++i]
    else files.push(args[i])
  }
  if (!files.length) {
    console.error('usage: survey.mjs [--detail] [--out DIR] <file.wasm>...')
    process.exit(2)
  }
  const results = []
  for (const file of files) {
    const buf = readFileSync(file)
    const { summary, icalls } = analyze(buf)
    summary.file = basename(file)
    const record = { ...summary }
    if (!detail) delete record._icalls
    else record._icalls = icalls
    if (!detail) delete record._icalls
    results.push(record)
    if (outDir) {
      mkdirSync(outDir, { recursive: true })
      writeFileSync(`${outDir}/${basename(file)}.json`, JSON.stringify(record, null, 2) + '\n')
    }
  }
  const aggregate = {
    binaries: results.length,
    bytes: results.reduce((a, r) => a + r.bytes, 0),
    functions: results.reduce((a, r) => a + r.features.definedFunctions, 0),
    tables: results.reduce((a, r) => a + r.tables.length, 0),
    importedTables: results.reduce((a, r) => a + r.features.importedTables, 0),
    tablesWithAnyWrite: results.reduce((a, r) => a + r.tables.filter((t) => t.writesAll > 0).length, 0),
    tablesWithReachableWrite: results.reduce((a, r) => a + r.tables.filter((t) => t.writesReachable > 0).length, 0),
    tablesExported: results.reduce((a, r) => a + r.tables.filter((t) => t.exported).length, 0),
    hostSealedTables: results.reduce((a, r) => a + r.tables.filter((t) => t.hostSealed).length, 0),
    binariesWithAnyTableWrite: results.filter((r) => r.tableWrites.anyAll > 0).map((r) => r.file),
    callIndirectTotal: results.reduce((a, r) => a + r.callIndirect.total, 0),
    buckets: {
      '0': results.reduce((a, r) => a + r.callIndirect.buckets['0'], 0),
      '1': results.reduce((a, r) => a + r.callIndirect.buckets['1'], 0),
      '2-4': results.reduce((a, r) => a + r.callIndirect.buckets['2-4'], 0),
      '5+': results.reduce((a, r) => a + r.callIndirect.buckets['5+'], 0),
    },
  }
  const doc = { aggregate, results }
  if (outDir) writeFileSync(`${outDir}/aggregate.json`, JSON.stringify(doc, null, 2) + '\n')
  process.stdout.write(JSON.stringify(doc, null, 2) + '\n')
}

if (process.argv[1] && process.argv[1].endsWith('survey.mjs')) main()
