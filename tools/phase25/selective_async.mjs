// Phase 25 Pure-JS Selective Continuation & Cooperative Task Switching
// Zero WebAssembly, zero JSPI: uses typed call-graph least fixed-point analysis
// to selectively transform ONLY may-suspend functions to async/await, keeping
// all other functions 100% synchronous.

import { readFileSync, writeFileSync, readdirSync, existsSync } from "node:fs";
import path from "node:path";

export const DEFAULT_SUSPENDING_IMPORTS = new Set([
  "unkernel_wasm_switch_to",
  "unkernel_wasm_snapshot_point",
  "wasi_snapshot_preview1_poll_oneoff",
  "wasi_snapshot_preview1_sched_yield",
  "wasi_snapshot_preview1_proc_exit",
]);

/**
 * Normalize a task ID (MoonBit Int64 { hi, lo }, BigInt, or Number) to a BigInt key.
 */
export function normalizeTaskKey(val) {
  if (typeof val === "bigint") return val;
  if (typeof val === "number") return BigInt(Math.trunc(val));
  if (val && typeof val === "object" && "hi" in val && "lo" in val) {
    return (BigInt(val.hi) << 32n) | BigInt(val.lo >>> 0);
  }
  return BigInt(val ?? 0);
}

/**
 * Pure-JS cooperative task switcher for `wasm_switch_to(prev, next, isNew, prevDead)`.
 * Uses Promises + queueMicrotask (O(1) host stack depth across 100,000+ switches).
 * No WebAssembly, no JSPI.
 */
export function createCooperativeSwitchHost({ onFork, onError } = {}) {
  const tasks = new Map();
  let currentKey = 0n;
  let switches = 0;
  let maxLiveTasks = 0;
  let stopped = false;
  let stopReason = null;

  function ensureTask(key) {
    let t = tasks.get(key);
    if (!t) {
      t = { key, waiter: null, fromPrev: null, dead: false };
      tasks.set(key, t);
      if (tasks.size > maxLiveTasks) maxLiveTasks = tasks.size;
    }
    return t;
  }

  function countPendingWaiters() {
    let count = 0;
    for (const t of tasks.values()) {
      if (t.waiter) count += 1;
    }
    return count;
  }

  function switchTo(prev, next, isNew, prevDead) {
    if (stopped) {
      return Promise.resolve(prev);
    }
    const prevKey = normalizeTaskKey(prev);
    const nextKey = normalizeTaskKey(next);
    switches += 1;

    if (currentKey === 0n && prevKey !== 0n) {
      currentKey = prevKey;
    }
    const cur = ensureTask(prevKey);
    if (prevDead) {
      cur.dead = true;
      tasks.delete(prevKey);
    }

    let nxt = tasks.get(nextKey);
    if (isNew || !nxt) {
      nxt = { key: nextKey, waiter: null, fromPrev: prev, dead: false };
      tasks.set(nextKey, nxt);
      if (tasks.size > maxLiveTasks) maxLiveTasks = tasks.size;
      if (typeof onFork === "function") {
        queueMicrotask(() => {
          if (stopped) return;
          currentKey = nextKey;
          Promise.resolve()
            .then(() => {
              if (stopped) return;
              return onFork(prev, next);
            })
            .catch((err) => {
              if (stopped) return;
              if (typeof onError === "function") onError(err);
            });
        });
      }
    } else if (nxt.waiter) {
      nxt.fromPrev = prev;
      const resume = nxt.waiter;
      nxt.waiter = null;
      currentKey = nextKey;
      resume(prev);
    }

    if (prevDead) {
      // Dead task must never resume (mirrors pthread_exit in ffi.c);
      // returning an unreferenced pending Promise lets V8 GC the async frames.
      return new Promise(() => {});
    }
    return new Promise((resolve) => {
      cur.waiter = resolve;
    });
  }

  /**
   * Stop the cooperative scheduler and cleanly resolve/cancel all pending continuations.
   * Ensures zero leaked waiter references or queued fork callbacks after shutdown.
   */
  function stop(reason = "shutdown") {
    if (stopped) {
      return {
        stopped: true,
        alreadyStopped: true,
        reason: stopReason,
        cancelledWaiters: 0,
        remainingTasks: tasks.size,
      };
    }
    stopped = true;
    stopReason = reason;

    const toResolve = [];
    for (const t of tasks.values()) {
      if (t.waiter) {
        toResolve.push({ resolve: t.waiter, value: t.fromPrev ?? 0n });
        t.waiter = null;
      }
    }
    tasks.clear();
    currentKey = 0n;

    for (const item of toResolve) {
      item.resolve(item.value);
    }

    return {
      stopped: true,
      alreadyStopped: false,
      reason: stopReason,
      cancelledWaiters: toResolve.length,
      remainingTasks: tasks.size,
    };
  }

  return {
    switchTo,
    stop,
    importFn: (_rt, prev, next, isNew, prevDead) =>
      switchTo(prev, next, isNew, prevDead),
    get taskCount() {
      return tasks.size;
    },
    get maxLiveTasks() {
      return maxLiveTasks;
    },
    get switchCount() {
      return switches;
    },
    get currentTaskKey() {
      return currentKey;
    },
    get stopped() {
      return stopped;
    },
    get stopReason() {
      return stopReason;
    },
    get pendingCount() {
      return countPendingWaiters();
    },
    get isQuiescent() {
      return stopped && tasks.size === 0 && countPendingWaiters() === 0;
    },
  };
}

/**
 * Create a complete Pure-JS Runtime object from `w2m_meta.json`, `host`, and optional `dataBin`.
 */
export function createRuntimeFromMeta(
  meta,
  host,
  { dataBin = null, memPages = null } = {},
) {
  const initPages = memPages ?? meta.memInitialPages ?? meta.mem_init_pages ?? 1;
  const maxPages = meta.memMaxPages ?? meta.mem_max_pages ?? Math.max(initPages, 65536);
  const byteLen = initPages * 65536;
  const memData = new Uint8Array(byteLen);
  const memObj = {
    data: memData,
    pages: initPages,
    byte_len: byteLen,
    max_pages: maxPages,
    dv: new DataView(memData.buffer, memData.byteOffset, memData.byteLength),
  };

  const table0 = new Int32Array(meta.table0 || []);
  const funcPacked = new Int32Array(meta.funcPacked || meta.func_packed || []);
  const funcSig = new Int32Array(meta.funcSig || meta.func_sig || []);
  const funcSlot = new Int32Array(meta.funcSlot || meta.func_slot || []);

  const rt = {
    mem: memObj,
    host,
    tables: [table0],
    data_segs: [],
    elem_segs: [[]],
    func_packed: funcPacked,
    func_sig: funcSig,
    func_slot: funcSlot,
  };

  // Initialize globals
  const globalsInit = meta.globalsInit || meta.globals_init || {};
  const globalsTypes = meta.globalsTypes || meta.globals_types || {};
  for (const [g, v] of Object.entries(globalsInit)) {
    const gtype = globalsTypes[g] || "Int32";
    const s = String(v).replace(/n$/, "");
    rt[g] = gtype === "Int64" ? BigInt(s) : Number(s);
  }

  // Initialize fn_sig_* tables
  if (Array.isArray(meta.sigLengths)) {
    meta.sigLengths.forEach((len, idx) => {
      rt[`fn_sig_${idx}`] = new Array(len);
    });
  }
  for (const [sig, len] of Object.entries(meta.sigLens || meta.sig_lens || {})) {
    rt[sig] = new Array(len);
  }
  for (const entry of [...(meta.hostAssigns || []), ...(meta.chunkAssigns || [])]) {
    const sig = entry[0];
    const slot = entry[1];
    if (!rt[sig]) rt[sig] = [];
    if (rt[sig].length <= slot) rt[sig].length = slot + 1;
  }

  // Wire host imports
  for (const [sig, slot, hname] of meta.hostAssigns || []) {
    rt[sig][slot] = host[hname];
  }

  // Load passive/active data segments from data.bin
  if (dataBin) {
    for (const [dst, srcOff, len] of meta.dataWrites || meta.data_writes || []) {
      memData.set(dataBin.subarray(srcOff, srcOff + len), dst);
    }
  }

  return rt;
}

/**
 * Rewrite occurrences of `targetSym(...)` in a single JS expression/statement line
 * to `(await targetSym(...))` using balanced-parenthesis matching.
 */
function rewriteCallInExpr(line, targetSym) {
  let out = "";
  let i = 0;
  let changed = false;
  const n = line.length;
  const tlen = targetSym.length;

  while (i < n) {
    const idx = line.indexOf(targetSym, i);
    if (idx === -1) {
      out += line.slice(i);
      break;
    }
    // Verify identifier boundary before targetSym
    if (idx > 0 && /[A-Za-z0-9_$.]/.test(line[idx - 1])) {
      out += line.slice(i, idx + tlen);
      i = idx + tlen;
      continue;
    }
    // Must be immediately followed by '('
    if (idx + tlen >= n || line[idx + tlen] !== "(") {
      out += line.slice(i, idx + tlen);
      i = idx + tlen;
      continue;
    }
    // Avoid double-awaiting
    const prefix = line.slice(0, idx).trimEnd();
    if (prefix.endsWith("await")) {
      out += line.slice(i, idx + tlen);
      i = idx + tlen;
      continue;
    }
    // Match balanced parentheses
    let depth = 0;
    let j = idx + tlen;
    let inStr = null;
    while (j < n) {
      const ch = line[j];
      if (inStr) {
        if (ch === "\\") {
          j += 2;
          continue;
        }
        if (ch === inStr) inStr = null;
      } else {
        if (ch === '"' || ch === "'" || ch === "`") {
          inStr = ch;
        } else if (ch === "(") {
          depth += 1;
        } else if (ch === ")") {
          depth -= 1;
          if (depth === 0) {
            j += 1;
            break;
          }
        }
      }
      j += 1;
    }
    if (depth !== 0) {
      out += line.slice(i, idx + tlen);
      i = idx + tlen;
      continue;
    }
    out += line.slice(i, idx);
    const callTxt = line.slice(idx, j);
    out += `(await ${callTxt})`;
    changed = true;
    i = j;
  }
  return [out, changed];
}

/**
 * Compute the typed least fixed-point may-suspend function set and apply
 * selective async/await transformation to split-JS chunk files in `splitDir`.
 */
export function applySelectiveAsync(
  splitDir,
  metaPath,
  { suspendingImports = DEFAULT_SUSPENDING_IMPORTS } = {},
) {
  const meta = JSON.parse(readFileSync(metaPath, "utf8"));
  const suspSet =
    suspendingImports instanceof Set
      ? suspendingImports
      : new Set(suspendingImports);

  const sigSlotToFn = new Map();
  const suspendingHostFns = new Set();
  const suspendingKeys = new Set();

  for (const entry of meta.hostAssigns || []) {
    const [sig, slot, hname] = entry;
    const sym = `host.${hname}`;
    sigSlotToFn.set(`${sig}:${slot}`, sym);
    if (suspSet.has(hname)) {
      suspendingHostFns.add(sym);
      suspendingKeys.add(`${sig}:${slot}`);
    }
  }
  for (const entry of meta.chunkAssigns || []) {
    const [sig, slot, _cname, fname] = entry;
    sigSlotToFn.set(`${sig}:${slot}`, fname);
  }

  const chunkFiles = readdirSync(splitDir)
    .filter((f) => /^chunk_\d+\.mjs$/.test(f))
    .sort();

  const fnDefRe = /^(?:async )?function (_M0FP\w+chunk__\d+\d+f__(\d+))\(/;
  const sameChunkCallRe = /(_M0FP\w+chunk__\d+\d+f__(\d+))\(/g;
  const tmpSigRe = /^\s*const (_tmp(?:\$\d+)?)\s*=\s*rt\.(fn_sig_\d+);/;
  const funcSlotRe =
    /^\s*const (_func(?:\$\d+)?)\s*=\s*(\d+) >>> 0 < (_tmp(?:\$\d+)?)\.length/;
  const funcIndRe = /^\s*const (_func(?:\$\d+)?)\s*=/;
  const stmtCallRe =
    /^(\s*)(?:((?:const |let )?[a-zA-Z0-9_$.]+)\s*=\s*|return\s+)?(_func(?:\$\d+)?)\((.*)\);$/;
  const hostDirectRe = /rt\.host\.([a-zA-Z0-9_]+)\(/g;

  const asyncFns = new Set();
  const asyncSigs = new Set();
  const totalFnNames = new Set();

  // Step 1: Typed Call-Graph Least Fixed-Point from w2m_meta.json
  const callGraph = meta.callGraph || meta.call_graph || null;
  const addressTakenBySig =
    meta.addressTakenBySig || meta.address_taken_by_sig || null;

  if (callGraph && addressTakenBySig) {
    const fnToTakenSigs = new Map();
    for (const [sig, syms] of Object.entries(addressTakenBySig)) {
      for (const sym of syms) {
        if (!fnToTakenSigs.has(sym)) fnToTakenSigs.set(sym, new Set());
        fnToTakenSigs.get(sym).add(sig);
        if (suspendingHostFns.has(sym)) {
          asyncSigs.add(sig);
        }
      }
    }

    for (const fname of Object.keys(callGraph)) {
      totalFnNames.add(fname);
    }

    let changed = true;
    while (changed) {
      changed = false;
      for (const [fname, entry] of Object.entries(callGraph)) {
        if (asyncFns.has(fname)) continue;
        let isA = false;
        for (const callee of entry.direct || []) {
          if (suspendingHostFns.has(callee) || asyncFns.has(callee)) {
            isA = true;
            break;
          }
        }
        if (!isA) {
          for (const isig of entry.indirectSigs || []) {
            if (asyncSigs.has(isig)) {
              isA = true;
              break;
            }
          }
        }
        if (isA) {
          asyncFns.add(fname);
          const taken = fnToTakenSigs.get(fname);
          if (taken) {
            for (const sig of taken) asyncSigs.add(sig);
          }
          changed = true;
        }
      }
    }
  }

  // Step 1b: Scan compiled JS chunks to catch moonc --release inlining or missing callGraph
  const jsCallersOf = new Map();
  const indirectCallers = new Set();
  const addCaller = (callee, caller) => {
    if (!jsCallersOf.has(callee)) jsCallersOf.set(callee, new Set());
    jsCallersOf.get(callee).add(caller);
  };

  for (const cf of chunkFiles) {
    const src = readFileSync(path.join(splitDir, cf), "utf8");
    const lines = src.split("\n");
    let curFn = null;
    const tmpToSig = new Map();

    for (const line of lines) {
      const m = fnDefRe.exec(line);
      if (m) {
        curFn = `f_${m[2]}`;
        totalFnNames.add(curFn);
        tmpToSig.clear();
        continue;
      }
      if (!curFn) continue;
      const ms = tmpSigRe.exec(line);
      if (ms) {
        tmpToSig.set(ms[1], ms[2]);
        continue;
      }
      const mf = funcSlotRe.exec(line);
      if (mf) {
        const sig = tmpToSig.get(mf[3]);
        const callee = sigSlotToFn.get(`${sig}:${mf[2]}`);
        if (callee) addCaller(callee, curFn);
        continue;
      }
      if (!callGraph && funcIndRe.test(line)) {
        indirectCallers.add(curFn);
      }
      sameChunkCallRe.lastIndex = 0;
      let sc;
      while ((sc = sameChunkCallRe.exec(line)) !== null) {
        addCaller(`f_${sc[2]}`, curFn);
      }
      hostDirectRe.lastIndex = 0;
      let hd;
      while ((hd = hostDirectRe.exec(line)) !== null) {
        const sym = `host.${hd[1]}`;
        if (suspendingHostFns.has(sym)) {
          addCaller(sym, curFn);
        }
      }
    }
  }

  if (!callGraph) {
    for (const ic of indirectCallers) asyncFns.add(ic);
    for (const sig of Object.keys(meta.sigLens || {})) asyncSigs.add(sig);
  }

  // Backward BFS through JS call graph
  const queue = [...asyncFns, ...suspendingHostFns];
  while (queue.length > 0) {
    const node = queue.shift();
    const callers = jsCallersOf.get(node);
    if (!callers) continue;
    for (const caller of callers) {
      if (!asyncFns.has(caller)) {
        asyncFns.add(caller);
        queue.push(caller);
      }
    }
  }

  const asyncSigSlots = new Set(suspendingKeys);
  for (const entry of meta.chunkAssigns || []) {
    const [sig, slot, _cname, fname] = entry;
    if (asyncFns.has(fname)) {
      asyncSigSlots.add(`${sig}:${slot}`);
    }
  }

  // Step 2: Transform ONLY may-suspend functions in each chunk_NNN.mjs
  let modifiedChunks = 0;
  for (const cf of chunkFiles) {
    const p = path.join(splitDir, cf);
    const src = readFileSync(p, "utf8");
    const lines = src.split("\n");
    const outLines = [];
    let curFn = null;
    let curIsAsync = false;
    let chunkModified = false;
    const tmpToSig = new Map();
    const funcVarMode = new Map(); // _func -> 'await' | 'maybe' | 'sync'

    for (let i = 0; i < lines.length; i++) {
      let line = lines[i];
      const m = fnDefRe.exec(line);
      if (m) {
        curFn = `f_${m[2]}`;
        curIsAsync = asyncFns.has(curFn);
        tmpToSig.clear();
        funcVarMode.clear();
        if (curIsAsync && !line.startsWith("async ")) {
          line = "async " + line;
          chunkModified = true;
        }
        outLines.push(line);
        continue;
      }

      if (!curIsAsync) {
        outLines.push(line);
        continue;
      }

      const ms = tmpSigRe.exec(line);
      if (ms) {
        tmpToSig.set(ms[1], ms[2]);
        outLines.push(line);
        continue;
      }

      const mf = funcSlotRe.exec(line);
      if (mf) {
        const fvar = mf[1];
        const slot = mf[2];
        const sig = tmpToSig.get(mf[3]);
        if (asyncSigSlots.has(`${sig}:${slot}`)) {
          funcVarMode.set(fvar, "await");
        } else {
          funcVarMode.set(fvar, "sync");
        }
        outLines.push(line);
        continue;
      }

      const mi = funcIndRe.exec(line);
      if (mi) {
        const fvar = mi[1];
        // Check if this indirect lookup is on an asyncSig (exact identifier match)
        let isIndAsync = false;
        let matchedAny = false;
        for (const [tmpName, sig] of tmpToSig.entries()) {
          const esc = tmpName.replace(/\$/g, "\\$");
          if (new RegExp(`(?<![\\w$])${esc}(?![\\w$])`).test(line)) {
            matchedAny = true;
            if (asyncSigs.has(sig)) {
              isIndAsync = true;
              break;
            }
          }
        }
        if (!matchedAny || isIndAsync) {
          funcVarMode.set(fvar, "maybe");
        } else {
          funcVarMode.set(fvar, "sync");
        }
        outLines.push(line);
        continue;
      }

      // Statement-level _func(...) call
      const mc = stmtCallRe.exec(line);
      if (mc) {
        const [, indent, lhs, fvar, args] = mc;
        const mode = funcVarMode.get(fvar) || "sync";
        if (mode === "await") {
          chunkModified = true;
          if (!lhs && line.trimStart().startsWith("return ")) {
            outLines.push(`${indent}return await ${fvar}(${args});`);
          } else if (lhs) {
            outLines.push(`${indent}${lhs} = await ${fvar}(${args});`);
          } else {
            outLines.push(`${indent}await ${fvar}(${args});`);
          }
          continue;
        } else if (mode === "maybe") {
          chunkModified = true;
          if (!lhs && line.trimStart().startsWith("return ")) {
            outLines.push(
              `${indent}{ const _r = ${fvar}(${args}); return _r instanceof Promise ? await _r : _r; }`,
            );
          } else if (lhs) {
            const declMatch = /^(const|let)\s+(.+)$/.exec(lhs);
            if (declMatch) {
              const varName = declMatch[2];
              outLines.push(
                `${indent}let ${varName}; { const _r = ${fvar}(${args}); ${varName} = _r instanceof Promise ? await _r : _r; }`,
              );
            } else {
              outLines.push(
                `${indent}{ const _r = ${fvar}(${args}); ${lhs} = _r instanceof Promise ? await _r : _r; }`,
              );
            }
          } else {
            outLines.push(
              `${indent}{ const _r = ${fvar}(${args}); if (_r instanceof Promise) await _r; }`,
            );
          }
          continue;
        }
      }

      // Expression-level calls to _func, same-chunk async functions, or direct rt.host.*
      let lineChanged = false;
      for (const [fvar, mode] of funcVarMode.entries()) {
        if ((mode === "await" || mode === "maybe") && line.includes(`${fvar}(`)) {
          const [nl, ch] = rewriteCallInExpr(line, fvar);
          if (ch) {
            line = nl;
            lineChanged = true;
          }
        }
      }

      sameChunkCallRe.lastIndex = 0;
      const scMatches = [];
      let sc;
      while ((sc = sameChunkCallRe.exec(line)) !== null) {
        if (asyncFns.has(`f_${sc[2]}`)) {
          scMatches.push(sc[1]);
        }
      }
      for (const sym of new Set(scMatches)) {
        const [nl, ch] = rewriteCallInExpr(line, sym);
        if (ch) {
          line = nl;
          lineChanged = true;
        }
      }

      hostDirectRe.lastIndex = 0;
      const hdMatches = [];
      let hd;
      while ((hd = hostDirectRe.exec(line)) !== null) {
        if (suspSet.has(hd[1])) {
          hdMatches.push(`rt.host.${hd[1]}`);
        }
      }
      for (const hsym of new Set(hdMatches)) {
        const [nl, ch] = rewriteCallInExpr(line, hsym);
        if (ch) {
          line = nl;
          lineChanged = true;
        }
      }

      if (lineChanged) chunkModified = true;
      outLines.push(line);
    }

    if (chunkModified) {
      writeFileSync(p, outLines.join("\n"), "utf8");
      modifiedChunks += 1;
    }
  }

  return {
    totalFuncs: totalFnNames.size,
    asyncFuncs: asyncFns.size,
    asyncFnNames: [...asyncFns].sort(),
    asyncSigs: [...asyncSigs].sort(),
    modifiedChunks,
  };
}
