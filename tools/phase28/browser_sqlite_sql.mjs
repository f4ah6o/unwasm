#!/usr/bin/env node
// Phase 28 Agent F: Real Browser Pure-JS SQLite SQL Execution Harness
//
// Runs real SQL workloads inside headless Chromium against an unwasm-compiled
// Pure-JS split-ESM sqlite3 module with:
//   - globalThis.WebAssembly deleted/undefined BEFORE importing any generated JS
//   - strict CSP (no 'unsafe-eval', no 'unsafe-inline')
//   - zero console errors and zero uncaught page errors
//   - real SQLite C ABI adapter (no faked/host-JS SQL execution)
//
// Zero external npm packages required. Compatible with Node 18+. Never uses import.meta.dirname.
//
// Usage:
//   node tools/phase28/browser_sqlite_sql.mjs --split-dir <dir> [--transport auto|http|cdp-file] [--timeout-ms 30000] [--out <report.json>]

import { spawn } from "node:child_process";
import crypto from "node:crypto";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import http from "node:http";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

import {
  BROWSER_RUNTIME_MJS,
  FILE_CSP_META,
  HTTP_CSP_HEADER,
  auditSplitDirForBrowser,
  buildHarnessHtml,
  detectBrowserEngines,
  startBrowserHarnessServer,
} from "../phase26/browser_compat.mjs";
import {
  STAGE_CONTRACTS,
  hashDirectoryTree,
  validateManifestStructure,
  verifyJsSyntax,
} from "../phase26/artifact_validation.mjs";

const SHA256_RE = /^[0-9a-f]{64}$/;

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

export const EXPECTED_UTF8_SAMPLE = "日本語テスト🚀";
export const EXPECTED_BLOB_BYTES = [0x00, 0x01, 0x7f, 0x80, 0xfe, 0xff, 0x42];
export const EXPECTED_BIGINT_VALUES = Object.freeze([
  Object.freeze({ label: "max_safe_plus_1", str: "9007199254740993", id: 10 }),
  Object.freeze({ label: "min_safe_minus_1", str: "-9007199254740993", id: 11 }),
  Object.freeze({ label: "int64_max", str: "9223372036854775807", id: 12 }),
  Object.freeze({ label: "int64_min", str: "-9223372036854775808", id: 13 }),
]);
export const EXPECTED_BIGINT_STR = EXPECTED_BIGINT_VALUES[0].str;

export const REQUIRED_SQLITE_ASSERTION_IDS = Object.freeze([
  "openMemory",
  "createTable",
  "insertRows",
  "selectCount",
  "selectValueById",
  "transactionRollback",
  "preparedStatement",
  "nullHandling",
  "utf8RoundTrip",
  "blobRoundTrip",
  "int64BigInt",
  "syntaxErrorRecovery",
  "closeAndReopen",
]);

/**
 * Unified SQLite assertion-suite validator used by BOTH browser execution and Node tests.
 * Rejects empty suites, missing required IDs, duplicate IDs, unexpected IDs, unexecuted
 * assertions, and failed assertions.
 */
export function evaluateSqliteAssertionSuite(
  assertions,
  requiredIds = REQUIRED_SQLITE_ASSERTION_IDS,
) {
  const requiredList = Array.isArray(requiredIds) ? requiredIds : [];
  const requiredSet = new Set(requiredList);
  const missingIds = [];
  const duplicateIds = [];
  const unexpectedIds = [];
  const unexecutedIds = [];
  const failedIds = [];

  if (requiredList.length === 0 || requiredSet.size !== requiredList.length) {
    return {
      ok: false,
      total: 0,
      passed: 0,
      requiredCount: requiredList.length,
      missingIds: [...requiredList],
      duplicateIds: [],
      unexpectedIds: [],
      unexecutedIds: [],
      failedIds: [],
      reason: "invalid_required_ids",
    };
  }

  if (assertions === null || typeof assertions !== "object") {
    return {
      ok: false,
      total: 0,
      passed: 0,
      requiredCount: requiredList.length,
      missingIds: [...requiredList],
      duplicateIds: [],
      unexpectedIds: [],
      unexecutedIds: [],
      failedIds: [],
      reason: "assertions_missing_or_invalid",
    };
  }

  const rawEntries = [];
  if (Array.isArray(assertions)) {
    for (let i = 0; i < assertions.length; i++) {
      const item = assertions[i];
      if (Array.isArray(item) && item.length >= 2 && typeof item[0] === "string") {
        rawEntries.push([item[0], item[1]]);
      } else if (item && typeof item === "object" && typeof item.id === "string") {
        rawEntries.push([item.id, item]);
      } else {
        rawEntries.push([`__invalid_entry_${i}`, item]);
      }
    }
  } else {
    for (const [id, entry] of Object.entries(assertions)) {
      rawEntries.push([id, entry]);
    }
  }

  if (rawEntries.length === 0) {
    return {
      ok: false,
      total: 0,
      passed: 0,
      requiredCount: requiredList.length,
      missingIds: [...requiredList],
      duplicateIds: [],
      unexpectedIds: [],
      unexecutedIds: [],
      failedIds: [],
      reason: "empty_assertions",
    };
  }

  const seen = new Set();
  const duplicateSet = new Set();
  let passed = 0;

  for (const [id, entry] of rawEntries) {
    if (seen.has(id)) {
      if (!duplicateSet.has(id)) {
        duplicateSet.add(id);
        duplicateIds.push(id);
      }
      continue;
    }
    seen.add(id);

    if (!requiredSet.has(id)) {
      unexpectedIds.push(id);
    }

    if (entry === null || typeof entry !== "object") {
      unexecutedIds.push(id);
      continue;
    }

    const status = typeof entry.status === "string" ? entry.status.toLowerCase() : null;
    if (
      entry.executed === false ||
      status === "skipped" ||
      status === "pending" ||
      status === "unexecuted"
    ) {
      unexecutedIds.push(id);
      continue;
    }

    const hasOk = Object.prototype.hasOwnProperty.call(entry, "ok");
    const hasPass = Object.prototype.hasOwnProperty.call(entry, "pass");
    const isPassed =
      (hasOk || hasPass) &&
      (!hasOk || entry.ok === true) &&
      (!hasPass || entry.pass === true);

    if (!isPassed) {
      failedIds.push(id);
    } else if (requiredSet.has(id)) {
      passed++;
    }
  }

  for (const id of requiredList) {
    if (!seen.has(id)) {
      missingIds.push(id);
    }
  }

  const ok =
    rawEntries.length > 0 &&
    missingIds.length === 0 &&
    duplicateIds.length === 0 &&
    unexpectedIds.length === 0 &&
    unexecutedIds.length === 0 &&
    failedIds.length === 0 &&
    passed === requiredList.length;

  let reason = null;
  if (!ok) {
    if (missingIds.length > 0) reason = "missing_required_assertions";
    else if (duplicateIds.length > 0) reason = "duplicate_assertion_ids";
    else if (unexpectedIds.length > 0) reason = "unexpected_assertion_ids";
    else if (unexecutedIds.length > 0) reason = "unexecuted_assertions";
    else if (failedIds.length > 0) reason = "failed_assertions";
    else reason = "assertion_count_mismatch";
  }

  return {
    ok,
    total: rawEntries.length,
    passed,
    requiredCount: requiredList.length,
    missingIds,
    duplicateIds,
    unexpectedIds,
    unexecutedIds,
    failedIds,
    reason,
  };
}

/**
 * Validates exact 64-bit signed integer roundtrip results against string expectations
 * converted via BigInt (NEVER via Number).
 */
export function validateInt64BigIntResults(
  cases,
  expectedCases = EXPECTED_BIGINT_VALUES,
) {
  if (!Array.isArray(cases) || cases.length === 0) {
    return { ok: false, reason: "empty_int64_cases", failedLabels: [] };
  }
  const expectedByLabel = new Map(expectedCases.map((c) => [c.label, c]));
  const seen = new Set();
  const failedLabels = [];
  const duplicateLabels = [];

  for (const entry of cases) {
    if (!entry || typeof entry !== "object" || typeof entry.label !== "string") {
      failedLabels.push("__invalid_case");
      continue;
    }
    if (seen.has(entry.label)) {
      duplicateLabels.push(entry.label);
      continue;
    }
    seen.add(entry.label);
    const exp = expectedByLabel.get(entry.label);
    if (!exp) {
      failedLabels.push(entry.label);
      continue;
    }
    const expBig = BigInt(exp.str);
    const actualBig =
      typeof entry.value === "bigint"
        ? entry.value
        : typeof entry.value === "string" && /^-?\d+$/.test(entry.value)
          ? BigInt(entry.value)
          : null;
    const isExact =
      entry.valueType === "bigint" &&
      actualBig !== null &&
      actualBig === expBig &&
      (typeof entry.value !== "string" || entry.value === exp.str);
    if (!isExact) {
      failedLabels.push(entry.label);
    }
  }

  const missingLabels = expectedCases
    .map((c) => c.label)
    .filter((label) => !seen.has(label));

  const ok =
    duplicateLabels.length === 0 &&
    missingLabels.length === 0 &&
    failedLabels.length === 0 &&
    seen.size === expectedCases.length;

  return {
    ok,
    checked: seen.size,
    expectedCount: expectedCases.length,
    missingLabels,
    duplicateLabels,
    failedLabels,
    reason: ok ? null : "int64_precision_mismatch",
  };
}


/**
 * Generates the browser ES module that:
 * 1. Deletes globalThis.WebAssembly before importing generated ESM chunks.
 * 2. Instantiates the Pure-JS SQLite runtime with proper (rt, ...) host imports.
 * 3. Wraps SQLite's real C ABI exports and executes the full required SQL workload.
 * 4. Reports exact timings, memory, CSP/error counts, and every assertion result.
 */
export function buildSqliteSqlHarnessMjs({
  transport = "cdp-file",
  splitBase = "./split",
  runtimePath = "./runtime.mjs",
} = {}) {
  const usePostBack = transport === "http";
  return `// Phase 28 Agent F Browser SQLite SQL Harness (strict CSP, zero WebAssembly)
const consoleErrors = [];
const pageErrors = [];

const origConsoleError = console.error.bind(console);
console.error = (...args) => {
  consoleErrors.push(args.map((a) => String(a)).join(" "));
  origConsoleError(...args);
};
window.addEventListener("error", (ev) => {
  pageErrors.push(ev.message || String(ev.error || ev));
});
window.addEventListener("unhandledrejection", (ev) => {
  pageErrors.push(String(ev.reason || ev));
});

// 1. Delete/disable globalThis.WebAssembly BEFORE importing any generated module.
try {
  delete globalThis.WebAssembly;
} catch {}
try {
  Object.defineProperty(globalThis, "WebAssembly", {
    value: undefined,
    configurable: true,
    writable: true,
  });
} catch {}

const webassemblyBeforeImport = typeof globalThis.WebAssembly;

async function emitReport(payload) {
  globalThis.__UNWASM_REPORT__ = payload;
  const el = document.getElementById("status");
  if (el) el.textContent = JSON.stringify(payload, null, 2);
  document.title = payload.ok ? "UNWASM_SQLITE_SQL_PASS" : "UNWASM_SQLITE_SQL_FAIL";
  ${
    usePostBack
      ? `await fetch("/report", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });`
      : ""
  }
}

const SQLITE_OK = 0;
const SQLITE_ROW = 100;
const SQLITE_DONE = 101;
const SQLITE_INTEGER = 1;
const SQLITE_FLOAT = 2;
const SQLITE_TEXT = 3;
const SQLITE_BLOB = 4;
const SQLITE_NULL = 5;
const SQLITE_TRANSIENT = -1;

function createSqliteHost(getRt) {
  return {
    env_emscripten_date_now: (_rt) => Date.now(),
    env_emscripten_get_now: (_rt) => performance.now(),
    env_emscripten_get_heap_max: (rt) => {
      const target = rt || getRt();
      return Math.min(2147483648, target.mem.max_pages * 65536) | 0;
    },
    env_emscripten_resize_heap: (rt, req) => {
      const target = rt || getRt();
      const mem = target.mem;
      const needPages = Math.ceil((req >>> 0) / 65536);
      if (needPages <= mem.pages) return 1;
      if (needPages > mem.max_pages) return 0;
      const next = new Uint8Array(needPages * 65536);
      next.set(mem.data);
      mem.data = next;
      mem.pages = needPages;
      mem.byte_len = next.length;
      mem.dv = new DataView(next.buffer, next.byteOffset, next.byteLength);
      return 1;
    },
    wasi_snapshot_preview1_clock_time_get: (rt, _clockId, _precision, outPtr) => {
      const target = rt || getRt();
      const ns = BigInt(Math.round(Date.now() * 1e6));
      target.mem.dv.setBigUint64(outPtr >>> 0, ns, true);
      return 0;
    },
    wasi_snapshot_preview1_environ_sizes_get: (rt, countPtr, bufSizePtr) => {
      const target = rt || getRt();
      target.mem.dv.setUint32(countPtr >>> 0, 0, true);
      target.mem.dv.setUint32(bufSizePtr >>> 0, 0, true);
      return 0;
    },
    wasi_snapshot_preview1_environ_get: () => 0,
    wasi_snapshot_preview1_fd_close: () => 0,
    wasi_snapshot_preview1_fd_sync: () => 0,
    wasi_snapshot_preview1_fd_write: (rt, _fd, iovsPtr, iovsLen, nwrittenPtr) => {
      const target = rt || getRt();
      let total = 0;
      for (let i = 0; i < (iovsLen >>> 0); i++) {
        total += target.mem.dv.getUint32(((iovsPtr >>> 0) + i * 8 + 4) >>> 0, true);
      }
      target.mem.dv.setUint32(nwrittenPtr >>> 0, total, true);
      return 0;
    },
    wasi_snapshot_preview1_fd_read: (rt, _fd, _iovsPtr, _iovsLen, nreadPtr) => {
      const target = rt || getRt();
      target.mem.dv.setUint32(nreadPtr >>> 0, 0, true);
      return 0;
    },
    wasi_snapshot_preview1_fd_seek: (rt, _fd, _off, _whence, newOffPtr) => {
      const target = rt || getRt();
      if (newOffPtr) target.mem.dv.setBigUint64(newOffPtr >>> 0, 0n, true);
      return 0;
    },
    wasi_snapshot_preview1_fd_fdstat_get: () => 0,
    env___syscall_openat: () => -44,
    env___syscall_faccessat: () => -44,
    env___syscall_stat64: () => -44,
    env___syscall_lstat64: () => -44,
    env___syscall_newfstatat: () => -44,
    env___syscall_fstat64: () => -44,
    env___syscall_readlinkat: () => -44,
    env___syscall_unlinkat: () => -44,
    env___syscall_rmdir: () => -44,
    env___syscall_mkdirat: () => -44,
    env___syscall_chmod: () => -44,
    env___syscall_fchmod: () => -44,
    env___syscall_fchown32: () => 0,
    env___syscall_fcntl64: () => 0,
    env___syscall_ioctl: () => 0,
    env___syscall_ftruncate64: () => 0,
    env___syscall_utimensat: () => 0,
    env___syscall_getcwd: (rt, bufPtr, size) => {
      const target = rt || getRt();
      if ((size >>> 0) >= 2) {
        target.mem.data[bufPtr >>> 0] = 0x2f;
        target.mem.data[(bufPtr >>> 0) + 1] = 0;
        return 2;
      }
      return -34;
    },
    env___syscall_geteuid32: () => 0,
    env__tzset_js: () => {},
    env__localtime_js: (rt, timeSec, tmPtr) => {
      const target = rt || getRt();
      const d = new Date(Number(timeSec) * 1000);
      const p = tmPtr >>> 0;
      target.mem.dv.setInt32(p + 0, d.getSeconds(), true);
      target.mem.dv.setInt32(p + 4, d.getMinutes(), true);
      target.mem.dv.setInt32(p + 8, d.getHours(), true);
      target.mem.dv.setInt32(p + 12, d.getDate(), true);
      target.mem.dv.setInt32(p + 16, d.getMonth(), true);
      target.mem.dv.setInt32(p + 20, d.getFullYear() - 1900, true);
      target.mem.dv.setInt32(p + 24, d.getDay(), true);
      const startOfYear = new Date(d.getFullYear(), 0, 1);
      const yday = Math.floor((d - startOfYear) / 86400000);
      target.mem.dv.setInt32(p + 28, yday, true);
      target.mem.dv.setInt32(p + 32, 0, true);
      return 0;
    },
    env__mmap_js: () => -12,
    env__munmap_js: () => 0,
  };
}

function createSqliteAdapter(rt, meta) {
  const encoder = new TextEncoder();
  const decoder = new TextDecoder("utf-8");

  const getExport = (name) => {
    const entry = (meta.exportsFn || {})[name];
    return entry ? rt[entry[0]][entry[1]] : null;
  };
  const requireExport = (name) => {
    const fn = getExport(name);
    if (!fn) throw new Error("Missing required SQLite export: " + name);
    return fn;
  };

  const closeExportName = getExport("sqlite3_close") ? "sqlite3_close" : "sqlite3_close_v2";
  const c = {
    initialize: getExport("sqlite3_initialize"),
    libversion: requireExport("sqlite3_libversion"),
    libversion_number: requireExport("sqlite3_libversion_number"),
    malloc: requireExport("sqlite3_malloc"),
    free: requireExport("sqlite3_free"),
    open: requireExport("sqlite3_open"),
    close: requireExport(closeExportName),
    exec: requireExport("sqlite3_exec"),
    prepare_v2: requireExport("sqlite3_prepare_v2"),
    bind_int: requireExport("sqlite3_bind_int"),
    bind_int64: requireExport("sqlite3_bind_int64"),
    bind_text: requireExport("sqlite3_bind_text"),
    bind_blob: requireExport("sqlite3_bind_blob"),
    bind_null: requireExport("sqlite3_bind_null"),
    step: requireExport("sqlite3_step"),
    finalize: requireExport("sqlite3_finalize"),
    column_count: requireExport("sqlite3_column_count"),
    column_type: requireExport("sqlite3_column_type"),
    column_int: requireExport("sqlite3_column_int"),
    column_int64: requireExport("sqlite3_column_int64"),
    column_text: requireExport("sqlite3_column_text"),
    column_blob: requireExport("sqlite3_column_blob"),
    column_bytes: requireExport("sqlite3_column_bytes"),
    errmsg: requireExport("sqlite3_errmsg"),
    errcode: requireExport("sqlite3_errcode"),
  };

  const allocBytes = (bytes) => {
    const size = Math.max(1, bytes.length);
    const ptr = c.malloc(rt, size);
    if (!ptr) throw new Error("sqlite3_malloc failed for size=" + size);
    if (bytes.length > 0) {
      rt.mem.data.set(bytes, ptr >>> 0);
    }
    return ptr;
  };

  const allocCStr = (str) => {
    const enc = encoder.encode(String(str));
    const buf = new Uint8Array(enc.length + 1);
    buf.set(enc, 0);
    buf[enc.length] = 0;
    return { ptr: allocBytes(buf), byteLen: enc.length };
  };

  const readCStr = (ptr) => {
    if (!ptr) return "";
    const mem = rt.mem.data;
    let end = ptr >>> 0;
    while (end < mem.length && mem[end] !== 0) end++;
    return decoder.decode(mem.subarray(ptr >>> 0, end));
  };

  const readBytes = (ptr, len) => {
    if (!ptr || len <= 0) return new Uint8Array(0);
    return rt.mem.data.slice(ptr >>> 0, (ptr >>> 0) + len);
  };

  const openDb = (filename = ":memory:") => {
    const dbPtrPtr = allocBytes(new Uint8Array(4));
    rt.mem.dv.setUint32(dbPtrPtr >>> 0, 0, true);
    const fnStr = allocCStr(filename);
    try {
      const rc = c.open(rt, fnStr.ptr, dbPtrPtr);
      const db = rt.mem.dv.getUint32(dbPtrPtr >>> 0, true);
      return { rc, db };
    } finally {
      c.free(rt, fnStr.ptr);
      c.free(rt, dbPtrPtr);
    }
  };

  const closeDb = (db) => c.close(rt, db);

  const execSql = (db, sql) => {
    const s = allocCStr(sql);
    const errPtrPtr = allocBytes(new Uint8Array(4));
    rt.mem.dv.setUint32(errPtrPtr >>> 0, 0, true);
    try {
      const rc = c.exec(rt, db, s.ptr, 0, 0, errPtrPtr);
      const errPtr = rt.mem.dv.getUint32(errPtrPtr >>> 0, true);
      let errmsg = "";
      if (errPtr) {
        errmsg = readCStr(errPtr);
        c.free(rt, errPtr);
      } else if (rc !== SQLITE_OK) {
        errmsg = readCStr(c.errmsg(rt, db));
      }
      return { rc, errmsg };
    } finally {
      c.free(rt, s.ptr);
      c.free(rt, errPtrPtr);
    }
  };

  const prepare = (db, sql) => {
    const s = allocCStr(sql);
    const stmtPtrPtr = allocBytes(new Uint8Array(4));
    rt.mem.dv.setUint32(stmtPtrPtr >>> 0, 0, true);
    try {
      const rc = c.prepare_v2(rt, db, s.ptr, s.byteLen + 1, stmtPtrPtr, 0);
      const stmt = rt.mem.dv.getUint32(stmtPtrPtr >>> 0, true);
      return { rc, stmt };
    } finally {
      c.free(rt, s.ptr);
      c.free(rt, stmtPtrPtr);
    }
  };

  const queryScalar = (db, sql) => {
    const prep = prepare(db, sql);
    if (prep.rc !== SQLITE_OK || !prep.stmt) {
      throw new Error("prepare failed for [" + sql + "]: rc=" + prep.rc + " err=" + readCStr(c.errmsg(rt, db)));
    }
    try {
      const stepRc = c.step(rt, prep.stmt);
      if (stepRc !== SQLITE_ROW) {
        return { stepRc, type: SQLITE_NULL, value: null };
      }
      const colType = c.column_type(rt, prep.stmt, 0);
      let value = null;
      if (colType === SQLITE_INTEGER) value = c.column_int(rt, prep.stmt, 0);
      else if (colType === SQLITE_TEXT) value = readCStr(c.column_text(rt, prep.stmt, 0));
      else if (colType === SQLITE_NULL) value = null;
      else if (colType === SQLITE_BLOB) {
        const len = c.column_bytes(rt, prep.stmt, 0);
        value = Array.from(readBytes(c.column_blob(rt, prep.stmt, 0), len));
      }
      return { stepRc, type: colType, value };
    } finally {
      c.finalize(rt, prep.stmt);
    }
  };

  return {
    c,
    closeExportName,
    allocBytes,
    allocCStr,
    readCStr,
    readBytes,
    openDb,
    closeDb,
    execSql,
    prepare,
    queryScalar,
  };
}

const REQUIRED_SQLITE_ASSERTION_IDS = ${JSON.stringify(REQUIRED_SQLITE_ASSERTION_IDS)};
const EXPECTED_BIGINT_VALUES = ${JSON.stringify(EXPECTED_BIGINT_VALUES)};
${evaluateSqliteAssertionSuite.toString()}
${validateInt64BigIntResults.toString()}

async function run() {
  const t0 = performance.now();
  const report = {
    ok: false,
    transport: ${JSON.stringify(transport)},
    userAgent: navigator.userAgent,
    webassemblyBeforeImport,
    webassemblyAfterExec: null,
    webassemblyDisabled: webassemblyBeforeImport === "undefined",
    cspEnforced: true,
    timingsMs: {
      metaFetch: 0,
      esmLoad: 0,
      instantiate: 0,
      sqlTotal: 0,
      total: 0,
    },
    memory: null,
    sqlite: {},
    assertions: {},
    assertionEntries: [],
    assertionSummary: null,
    consoleErrorCount: 0,
    pageErrorCount: 0,
    consoleErrors: [],
    pageErrors: [],
    error: null,
  };

  try {
    if (webassemblyBeforeImport !== "undefined") {
      throw new Error("globalThis.WebAssembly was not undefined before import: " + webassemblyBeforeImport);
    }

    const { createRuntimeFromMeta } = await import(${JSON.stringify(runtimePath)});
    const tMeta0 = performance.now();
    const meta = globalThis.__UNWASM_META__
      ? globalThis.__UNWASM_META__
      : await (async () => {
          const r = await fetch(${JSON.stringify(splitBase + "/w2m_meta.json")});
          if (!r.ok) throw new Error("Failed to fetch w2m_meta.json: " + r.status);
          return await r.json();
        })();

    let dataBin = null;
    if (globalThis.__UNWASM_DATA_B64__) {
      const binStr = atob(globalThis.__UNWASM_DATA_B64__);
      const bytes = new Uint8Array(binStr.length);
      for (let i = 0; i < binStr.length; i++) bytes[i] = binStr.charCodeAt(i);
      dataBin = bytes;
    } else {
      const r = await fetch(${JSON.stringify(splitBase + "/data.bin")});
      if (r.ok) dataBin = new Uint8Array(await r.arrayBuffer());
    }
    report.timingsMs.metaFetch = +(performance.now() - tMeta0).toFixed(3);

    const tLoad0 = performance.now();
    const idxMod = await import(${JSON.stringify(splitBase + "/index.mjs")});
    report.timingsMs.esmLoad = +(performance.now() - tLoad0).toFixed(3);

    const tInst0 = performance.now();
    let rtRef = null;
    const baseHost = createSqliteHost(() => rtRef);
    const host = {};
    for (const [, , hname] of meta.hostAssigns || []) {
      host[hname] = baseHost[hname] || (() => 0);
    }
    const rt = createRuntimeFromMeta(meta, host, {
      dataBin,
      memPages: meta.memInitial || 128,
    });
    rtRef = rt;
    idxMod.registerAll(rt);
    if (meta.startCall) {
      rt[meta.startCall[0]][meta.startCall[1]](rt);
    }
    report.timingsMs.instantiate = +(performance.now() - tInst0).toFixed(3);

    const sq = createSqliteAdapter(rt, meta);
    const initRc = sq.c.initialize ? sq.c.initialize(rt) : 0;
    const libversion = sq.readCStr(sq.c.libversion(rt));
    const libversionNumber = sq.c.libversion_number(rt);

    report.sqlite = {
      libversion,
      libversionNumber,
      initRc,
      closeExportName: sq.closeExportName,
      chunkCount: Object.keys(idxMod.chunks || {}).length,
      memPagesStart: rt.mem.pages,
      memBytesStart: rt.mem.byte_len,
    };

    const tSql0 = performance.now();
    const a = report.assertions;
    const recordAssertion = (id, details) => {
      const passed = Boolean(details && details.pass === true);
      const entry = { id, executed: true, ok: passed, ...details, pass: passed };
      a[id] = entry;
      report.assertionEntries.push(entry);
    };

    // 1. Open :memory: DB
    const opened1 = sq.openDb(":memory:");
    recordAssertion("openMemory", { rc: opened1.rc, dbHandlePositive: opened1.db > 0, pass: opened1.rc === SQLITE_OK && opened1.db > 0 });
    const db = opened1.db;

    // 2. CREATE TABLE & INSERT
    const createRes = sq.execSql(db, "CREATE TABLE items(id INTEGER PRIMARY KEY, value TEXT);");
    recordAssertion("createTable", { rc: createRes.rc, errmsg: createRes.errmsg, pass: createRes.rc === SQLITE_OK });

    const insertRes = sq.execSql(db, "INSERT INTO items VALUES (1, 'alpha'), (2, 'beta');");
    recordAssertion("insertRows", { rc: insertRes.rc, errmsg: insertRes.errmsg, pass: insertRes.rc === SQLITE_OK });

    // 3. SELECT COUNT(*) -> 2
    const countRes = sq.queryScalar(db, "SELECT COUNT(*) FROM items;");
    recordAssertion("selectCount", { value: countRes.value, pass: countRes.stepRc === SQLITE_ROW && countRes.value === 2 });

    // 4. SELECT value WHERE id = 2 -> 'beta'
    const valRes = sq.queryScalar(db, "SELECT value FROM items WHERE id = 2;");
    recordAssertion("selectValueById", { value: valRes.value, pass: valRes.stepRc === SQLITE_ROW && valRes.value === "beta" });

    // 5. Transaction + ROLLBACK
    const txBegin = sq.execSql(db, "BEGIN;");
    const txInsert = sq.execSql(db, "INSERT INTO items VALUES (3, 'should-rollback');");
    const txCountInside = sq.queryScalar(db, "SELECT COUNT(*) FROM items;").value;
    const txRollback = sq.execSql(db, "ROLLBACK;");
    const txCountAfter = sq.queryScalar(db, "SELECT COUNT(*) FROM items;").value;
    const txId3After = sq.queryScalar(db, "SELECT COUNT(*) FROM items WHERE id = 3;").value;
    recordAssertion("transactionRollback", {
      beginRc: txBegin.rc,
      insertRc: txInsert.rc,
      countInsideTx: txCountInside,
      rollbackRc: txRollback.rc,
      countAfterRollback: txCountAfter,
      id3CountAfterRollback: txId3After,
      pass:
        txBegin.rc === SQLITE_OK &&
        txInsert.rc === SQLITE_OK &&
        txCountInside === 3 &&
        txRollback.rc === SQLITE_OK &&
        txCountAfter === 2 &&
        txId3After === 0,
    });

    // 6. Prepared statement: bind_int, bind_int64 (BigInt), bind_text (UTF-8), bind_null, bind_blob
    const createRich = sq.execSql(
      db,
      "CREATE TABLE rich(id INTEGER PRIMARY KEY, i64 INTEGER, txt TEXT, nullable TEXT, raw BLOB);",
    );
    const utf8Text = ${JSON.stringify(EXPECTED_UTF8_SAMPLE)};
    const blobBytes = new Uint8Array(${JSON.stringify(EXPECTED_BLOB_BYTES)});
    const primaryBigIntCase = EXPECTED_BIGINT_VALUES[0];
    const primaryBigIntVal = BigInt(primaryBigIntCase.str);

    const insPrep = sq.prepare(db, "INSERT INTO rich(id, i64, txt, nullable, raw) VALUES (?, ?, ?, ?, ?);");
    const txtAlloc = sq.allocCStr(utf8Text);
    const blobAlloc = sq.allocBytes(blobBytes);
    let bindRcs = {};
    let insStepRc = -1;
    let insFinRc = -1;
    try {
      bindRcs.id = sq.c.bind_int(rt, insPrep.stmt, 1, primaryBigIntCase.id);
      bindRcs.i64 = sq.c.bind_int64(rt, insPrep.stmt, 2, primaryBigIntVal);
      bindRcs.txt = sq.c.bind_text(rt, insPrep.stmt, 3, txtAlloc.ptr, txtAlloc.byteLen, SQLITE_TRANSIENT);
      bindRcs.nullable = sq.c.bind_null(rt, insPrep.stmt, 4);
      bindRcs.raw = sq.c.bind_blob(rt, insPrep.stmt, 5, blobAlloc, blobBytes.length, SQLITE_TRANSIENT);
      insStepRc = sq.c.step(rt, insPrep.stmt);
    } finally {
      sq.c.free(rt, txtAlloc.ptr);
      sq.c.free(rt, blobAlloc);
      insFinRc = sq.c.finalize(rt, insPrep.stmt);
    }

    const selPrep = sq.prepare(db, "SELECT id, i64, txt, nullable, raw FROM rich WHERE id = ?;");
    let selBindRc = -1;
    let selStepRc = -1;
    let selDoneRc = -1;
    let selFinRc = -1;
    let outId = null;
    let outI64 = null;
    let outTxt = null;
    let outNullType = null;
    let outBlobLen = null;
    let outBlob = null;
    try {
      selBindRc = sq.c.bind_int(rt, selPrep.stmt, 1, primaryBigIntCase.id);
      selStepRc = sq.c.step(rt, selPrep.stmt);
      if (selStepRc === SQLITE_ROW) {
        outId = sq.c.column_int(rt, selPrep.stmt, 0);
        outI64 = sq.c.column_int64(rt, selPrep.stmt, 1);
        outTxt = sq.readCStr(sq.c.column_text(rt, selPrep.stmt, 2));
        outNullType = sq.c.column_type(rt, selPrep.stmt, 3);
        outBlobLen = sq.c.column_bytes(rt, selPrep.stmt, 4);
        const blobPtr = sq.c.column_blob(rt, selPrep.stmt, 4);
        outBlob = Array.from(sq.readBytes(blobPtr, outBlobLen));
      }
      selDoneRc = sq.c.step(rt, selPrep.stmt);
    } finally {
      selFinRc = sq.c.finalize(rt, selPrep.stmt);
    }

    const allBindsOk = Object.values(bindRcs).every((v) => v === SQLITE_OK);
    recordAssertion("preparedStatement", {
      createRichRc: createRich.rc,
      prepareInsertRc: insPrep.rc,
      bindRcs,
      insertStepRc: insStepRc,
      insertFinalizeRc: insFinRc,
      prepareSelectRc: selPrep.rc,
      selectBindRc: selBindRc,
      selectStepRc: selStepRc,
      selectDoneRc: selDoneRc,
      selectFinalizeRc: selFinRc,
      outId,
      pass:
        createRich.rc === SQLITE_OK &&
        insPrep.rc === SQLITE_OK &&
        allBindsOk &&
        insStepRc === SQLITE_DONE &&
        insFinRc === SQLITE_OK &&
        selPrep.rc === SQLITE_OK &&
        selBindRc === SQLITE_OK &&
        selStepRc === SQLITE_ROW &&
        selDoneRc === SQLITE_DONE &&
        selFinRc === SQLITE_OK &&
        outId === primaryBigIntCase.id,
    });
    recordAssertion("nullHandling", {
      columnType: outNullType,
      expectedType: SQLITE_NULL,
      pass: outNullType === SQLITE_NULL,
    });
    recordAssertion("utf8RoundTrip", {
      value: outTxt,
      expected: utf8Text,
      pass: outTxt === utf8Text,
    });
    const expectedBlobArr = Array.from(blobBytes);
    recordAssertion("blobRoundTrip", {
      byteLength: outBlobLen,
      bytes: outBlob,
      expected: expectedBlobArr,
      pass:
        outBlobLen === expectedBlobArr.length &&
        Array.isArray(outBlob) &&
        outBlob.length === expectedBlobArr.length &&
        outBlob.every((b, i) => b === expectedBlobArr[i]),
    });

    // 6b. True 64-bit BigInt roundtrip across ALL 4 boundary values (never via Number)
    const int64Results = [];
    for (const tc of EXPECTED_BIGINT_VALUES) {
      const expectedBig = BigInt(tc.str);
      let actualVal = null;
      let insertRc = SQLITE_OK;
      let selectRc = SQLITE_OK;
      if (tc.id === primaryBigIntCase.id) {
        actualVal = outI64;
      } else {
        const ins64 = sq.prepare(db, "INSERT INTO rich(id, i64, txt, nullable, raw) VALUES (?, ?, '', NULL, X'');");
        try {
          const bId = sq.c.bind_int(rt, ins64.stmt, 1, tc.id);
          const bI64 = sq.c.bind_int64(rt, ins64.stmt, 2, expectedBig);
          const stRc = sq.c.step(rt, ins64.stmt);
          insertRc = bId === SQLITE_OK && bI64 === SQLITE_OK && stRc === SQLITE_DONE ? SQLITE_OK : -1;
        } finally {
          sq.c.finalize(rt, ins64.stmt);
        }
        const sel64 = sq.prepare(db, "SELECT i64 FROM rich WHERE id = ?;");
        try {
          const bId = sq.c.bind_int(rt, sel64.stmt, 1, tc.id);
          const stRc = sq.c.step(rt, sel64.stmt);
          if (bId === SQLITE_OK && stRc === SQLITE_ROW) {
            actualVal = sq.c.column_int64(rt, sel64.stmt, 0);
          } else {
            selectRc = -1;
          }
        } finally {
          sq.c.finalize(rt, sel64.stmt);
        }
      }
      const actualStr = typeof actualVal === "bigint" ? actualVal.toString() : String(actualVal);
      int64Results.push({
        label: tc.label,
        id: tc.id,
        valueType: typeof actualVal,
        value: actualStr,
        expected: tc.str,
        insertRc,
        selectRc,
        pass:
          insertRc === SQLITE_OK &&
          selectRc === SQLITE_OK &&
          typeof actualVal === "bigint" &&
          actualVal === expectedBig &&
          actualStr === tc.str,
      });
    }
    const int64Validation = validateInt64BigIntResults(int64Results, EXPECTED_BIGINT_VALUES);
    const allInt64Pass =
      int64Validation.ok && int64Results.every((item) => item.pass === true);
    recordAssertion("int64BigInt", {
      valueType: int64Results.every((x) => x.valueType === "bigint") ? "bigint" : "mixed",
      value: int64Results[0] ? int64Results[0].value : null,
      expected: primaryBigIntCase.str,
      cases: int64Results,
      validation: int64Validation,
      pass: allInt64Pass,
    });

    // 7. SQL syntax error handling + continued valid query
    const badRes = sq.execSql(db, "SELEC BROKEN SYNTAX;;;");
    const afterErrCount = sq.queryScalar(db, "SELECT COUNT(*) FROM items;").value;
    recordAssertion("syntaxErrorRecovery", {
      errorRc: badRes.rc,
      errmsg: badRes.errmsg,
      countAfterError: afterErrCount,
      pass: badRes.rc !== SQLITE_OK && badRes.errmsg.length > 0 && afterErrCount === 2,
    });

    // 8. Close and reopen fresh DB handle
    const close1Rc = sq.closeDb(db);
    const opened2 = sq.openDb(":memory:");
    let reopenCreateRc = -1;
    let reopenInsertRc = -1;
    let reopenValue = null;
    let close2Rc = -1;
    if (opened2.rc === SQLITE_OK && opened2.db > 0) {
      reopenCreateRc = sq.execSql(opened2.db, "CREATE TABLE reopen_check(k TEXT);").rc;
      reopenInsertRc = sq.execSql(opened2.db, "INSERT INTO reopen_check VALUES ('fresh-ok');").rc;
      reopenValue = sq.queryScalar(opened2.db, "SELECT k FROM reopen_check;").value;
      close2Rc = sq.closeDb(opened2.db);
    }
    recordAssertion("closeAndReopen", {
      closeExportUsed: sq.closeExportName,
      close1Rc,
      reopenRc: opened2.rc,
      reopenHandlePositive: opened2.db > 0,
      reopenCreateRc,
      reopenInsertRc,
      reopenValue,
      close2Rc,
      pass:
        close1Rc === SQLITE_OK &&
        opened2.rc === SQLITE_OK &&
        opened2.db > 0 &&
        reopenCreateRc === SQLITE_OK &&
        reopenInsertRc === SQLITE_OK &&
        reopenValue === "fresh-ok" &&
        close2Rc === SQLITE_OK,
    });

    report.timingsMs.sqlTotal = +(performance.now() - tSql0).toFixed(3);
    report.sqlite.memPagesEnd = rt.mem.pages;
    report.sqlite.memBytesEnd = rt.mem.byte_len;
    report.assertionSummary = evaluateSqliteAssertionSuite(
      report.assertionEntries,
      REQUIRED_SQLITE_ASSERTION_IDS,
    );
    report.ok = report.assertionSummary.ok;
  } catch (err) {
    report.ok = false;
    report.error = err && err.stack ? err.stack : String(err);
  }

  report.webassemblyAfterExec = typeof globalThis.WebAssembly;
  report.webassemblyDisabled =
    report.webassemblyBeforeImport === "undefined" &&
    report.webassemblyAfterExec === "undefined";

  if (performance && performance.memory) {
    report.memory = {
      usedJSHeapSize: performance.memory.usedJSHeapSize,
      totalJSHeapSize: performance.memory.totalJSHeapSize,
      jsHeapSizeLimit: performance.memory.jsHeapSizeLimit,
    };
  }

  report.timingsMs.total = +(performance.now() - t0).toFixed(3);
  report.consoleErrorCount = consoleErrors.length;
  report.pageErrorCount = pageErrors.length;
  report.consoleErrors = consoleErrors;
  report.pageErrors = pageErrors;
  if (consoleErrors.length > 0 || pageErrors.length > 0) {
    report.ok = false;
  }

  await emitReport(report);
}

run();
`;
}

function createCdpSession(wsUrl) {
  const u = new URL(wsUrl);
  const host = u.hostname;
  const port = Number(u.port);
  const wsPath = u.pathname + u.search;

  let sock = null;
  let buf = Buffer.alloc(0);
  let upgraded = false;
  let nextId = 1;
  const pending = new Map();
  const listeners = [];

  function sendFrame(text) {
    const payload = Buffer.from(text, "utf8");
    const mask = crypto.randomBytes(4);
    let hdr;
    if (payload.length < 126) {
      hdr = Buffer.from([0x81, 0x80 | payload.length]);
    } else if (payload.length < 65536) {
      hdr = Buffer.alloc(4);
      hdr[0] = 0x81;
      hdr[1] = 0x80 | 126;
      hdr.writeUInt16BE(payload.length, 2);
    } else {
      hdr = Buffer.alloc(10);
      hdr[0] = 0x81;
      hdr[1] = 0x80 | 127;
      hdr.writeBigUInt64BE(BigInt(payload.length), 2);
    }
    const masked = Buffer.from(payload);
    for (let i = 0; i < masked.length; i++) masked[i] ^= mask[i & 3];
    sock.write(Buffer.concat([hdr, mask, masked]));
  }

  function processFrames() {
    while (buf.length >= 2) {
      const opcode = buf[0] & 0x0f;
      const len7 = buf[1] & 0x7f;
      let offset = 2;
      let len = len7;
      if (len7 === 126) {
        if (buf.length < 4) return;
        len = buf.readUInt16BE(2);
        offset = 4;
      } else if (len7 === 127) {
        if (buf.length < 10) return;
        len = Number(buf.readBigUInt64BE(2));
        offset = 10;
      }
      if (buf.length < offset + len) return;
      const frameData = buf.subarray(offset, offset + len);
      buf = buf.subarray(offset + len);
      if (opcode === 0x1) {
        let msg;
        try {
          msg = JSON.parse(frameData.toString("utf8"));
        } catch {
          continue;
        }
        if (msg.id && pending.has(msg.id)) {
          const { resolve, reject } = pending.get(msg.id);
          pending.delete(msg.id);
          if (msg.error) reject(new Error(JSON.stringify(msg.error)));
          else resolve(msg.result);
        } else {
          for (const fn of listeners) fn(msg);
        }
      } else if (opcode === 0x8) {
        sock.end();
      }
    }
  }

  const ready = new Promise((resolve, reject) => {
    const key = crypto.randomBytes(16).toString("base64");
    sock = net.connect(port, host, () => {
      sock.write(
        `GET ${wsPath} HTTP/1.1\r\nHost: ${host}:${port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: ${key}\r\nSec-WebSocket-Version: 13\r\n\r\n`,
      );
    });
    sock.on("data", (d) => {
      buf = Buffer.concat([buf, d]);
      if (!upgraded) {
        const idx = buf.indexOf("\r\n\r\n");
        if (idx === -1) return;
        upgraded = true;
        buf = buf.subarray(idx + 4);
        resolve();
      }
      processFrames();
    });
    sock.on("error", reject);
  });

  return {
    ready,
    send: (method, params = {}) =>
      new Promise((resolve, reject) => {
        const id = nextId++;
        pending.set(id, { resolve, reject });
        sendFrame(JSON.stringify({ id, method, params }));
      }),
    onEvent: (fn) => listeners.push(fn),
    close: () => {
      try {
        sock.end();
        sock.destroy();
      } catch {}
    },
  };
}

function fetchJson(url) {
  return new Promise((resolve, reject) => {
    http
      .get(url, (res) => {
        let body = "";
        res.on("data", (c) => (body += c));
        res.on("end", () => {
          try {
            resolve(JSON.parse(body));
          } catch (err) {
            reject(err);
          }
        });
      })
      .on("error", reject);
  });
}

function waitForDevtoolsPort(proc, timeoutMs = 10000) {
  return new Promise((resolve, reject) => {
    let stderrBuf = "";
    const timer = setTimeout(
      () => reject(new Error(`Timed out waiting for DevTools port. stderr=${stderrBuf.slice(-500)}`)),
      timeoutMs,
    );
    proc.stderr.on("data", (d) => {
      const s = d.toString("utf8");
      if (stderrBuf.length < 16384) stderrBuf += s;
      const m = s.match(/DevTools listening on ws:\/\/127\.0\.0\.1:(\d+)\//);
      if (m) {
        clearTimeout(timer);
        resolve(Number(m[1]));
      }
    });
    proc.once("exit", (code) => {
      clearTimeout(timer);
      reject(new Error(`Chromium exited early with code ${code}. stderr=${stderrBuf.slice(-500)}`));
    });
  });
}

async function waitForPageTarget(cdpPort, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const list = await fetchJson(`http://127.0.0.1:${cdpPort}/json/list`);
      const page =
        list.find((t) => t.type === "page" && t.url === "about:blank") ||
        list.find((t) => t.type === "page");
      if (page) return page;
    } catch {}
    await new Promise((r) => setTimeout(r, 50));
  }
  throw new Error("No Chromium page target found");
}

async function runViaCdpFile({ execPath, splitDir, timeoutMs, tmpRoot }) {
  const baseTmp = existsSync(tmpRoot) ? tmpRoot : os.tmpdir();
  const stageDir = mkdtempSync(path.join(baseTmp, "unwasm-p28f-cdpfile-"));
  const userDataDir = path.join(stageDir, "udd");
  mkdirSync(userDataDir, { recursive: true });

  const splitLink = path.join(stageDir, "split");
  symlinkSync(path.resolve(splitDir), splitLink, "dir");

  writeFileSync(path.join(stageDir, "runtime.mjs"), BROWSER_RUNTIME_MJS, "utf8");

  const metaJson = readFileSync(path.join(splitDir, "w2m_meta.json"), "utf8");
  const dataPath = path.join(splitDir, "data.bin");
  const dataB64 = existsSync(dataPath) ? readFileSync(dataPath).toString("base64") : "";
  writeFileSync(
    path.join(stageDir, "preload_data.mjs"),
    `globalThis.__UNWASM_META__ = ${metaJson};\nglobalThis.__UNWASM_DATA_B64__ = ${JSON.stringify(dataB64)};\n`,
    "utf8",
  );

  const harness = buildSqliteSqlHarnessMjs({
    transport: "cdp-file",
    splitBase: "./split",
    runtimePath: "./runtime.mjs",
  });
  writeFileSync(path.join(stageDir, "harness.mjs"), `import "./preload_data.mjs";\n${harness}`, "utf8");
  writeFileSync(
    path.join(stageDir, "index.html"),
    buildHarnessHtml({
      title: "unwasm Phase 28 SQLite SQL Test",
      harnessSrc: "./harness.mjs",
      cspMeta: FILE_CSP_META,
    }),
    "utf8",
  );

  const fileUrl = `file://${path.join(stageDir, "index.html")}`;
  const proc = spawn(
    execPath,
    [
      "--headless=new",
      "--no-sandbox",
      "--no-zygote",
      "--disable-gpu",
      "--disable-dev-shm-usage",
      "--disable-background-networking",
      "--disable-component-update",
      "--disable-sync",
      "--disable-extensions",
      "--no-first-run",
      "--allow-file-access-from-files",
      "--remote-debugging-port=0",
      `--user-data-dir=${userDataDir}`,
      "about:blank",
    ],
    { stdio: ["ignore", "ignore", "pipe"] },
  );

  let cdp = null;
  try {
    const cdpPort = await waitForDevtoolsPort(proc, Math.min(timeoutMs, 10000));
    const page = await waitForPageTarget(cdpPort, 5000);

    cdp = createCdpSession(page.webSocketDebuggerUrl);
    await cdp.ready;

    const cdpConsoleErrors = [];
    const cdpPageErrors = [];
    await cdp.send("Runtime.enable");
    cdp.onEvent((msg) => {
      if (msg.method === "Runtime.exceptionThrown") {
        const d = msg.params?.exceptionDetails;
        cdpPageErrors.push(d?.exception?.description || d?.text || "exceptionThrown");
      } else if (msg.method === "Runtime.consoleAPICalled" && msg.params?.type === "error") {
        const args = (msg.params.args || []).map((a) => a.value ?? a.description ?? "").join(" ");
        cdpConsoleErrors.push(args);
      }
    });

    const nav = await cdp.send("Page.navigate", { url: fileUrl });
    if (nav?.errorText) {
      throw new Error(`Page.navigate failed: ${nav.errorText}`);
    }

    const deadline = Date.now() + timeoutMs;
    let report = null;
    while (Date.now() < deadline) {
      const ev = await cdp.send("Runtime.evaluate", {
        expression: "globalThis.__UNWASM_REPORT__ ? JSON.stringify(globalThis.__UNWASM_REPORT__) : null",
        returnByValue: true,
      });
      const val = ev?.result?.value;
      if (typeof val === "string") {
        report = JSON.parse(val);
        break;
      }
      await new Promise((r) => setTimeout(r, 100));
    }
    if (!report) {
      throw new Error(
        `Timed out after ${timeoutMs}ms waiting for __UNWASM_REPORT__ (pageErrors=${JSON.stringify(cdpPageErrors)})`,
      );
    }
    if (cdpConsoleErrors.length > 0) {
      report.consoleErrors = [...new Set([...(report.consoleErrors || []), ...cdpConsoleErrors])];
      report.consoleErrorCount = report.consoleErrors.length;
      report.ok = false;
    }
    if (cdpPageErrors.length > 0) {
      report.pageErrors = [...new Set([...(report.pageErrors || []), ...cdpPageErrors])];
      report.pageErrorCount = report.pageErrors.length;
      report.ok = false;
    }
    return { transportUsed: "cdp-file", cspPolicy: FILE_CSP_META, browserReport: report };
  } finally {
    if (cdp) cdp.close();
    if (proc && !proc.killed) {
      try {
        proc.kill("SIGTERM");
      } catch {}
      await new Promise((r) => setTimeout(r, 150));
      try {
        proc.kill("SIGKILL");
      } catch {}
    }
    try {
      rmSync(stageDir, { recursive: true, force: true });
    } catch {}
  }
}

async function runViaHttp({ execPath, splitDir, timeoutMs, tmpRoot }) {
  const baseTmp = existsSync(tmpRoot) ? tmpRoot : os.tmpdir();
  const userDataDir = mkdtempSync(path.join(baseTmp, "unwasm-p28f-http-"));
  const harnessMjs = buildSqliteSqlHarnessMjs({
    transport: "http",
    splitBase: "/split",
    runtimePath: "/runtime.mjs",
  });
  const srv = await startBrowserHarnessServer({ splitDir, mode: "sqlite3", harnessMjs });

  const proc = spawn(
    execPath,
    [
      "--headless=new",
      "--no-sandbox",
      "--no-zygote",
      "--disable-gpu",
      "--disable-dev-shm-usage",
      "--disable-background-networking",
      "--disable-component-update",
      "--disable-sync",
      "--disable-extensions",
      "--no-first-run",
      "--remote-debugging-port=0",
      `--user-data-dir=${userDataDir}`,
      "about:blank",
    ],
    { stdio: ["ignore", "ignore", "pipe"] },
  );

  let cdp = null;
  try {
    const cdpPort = await waitForDevtoolsPort(proc, Math.min(timeoutMs, 10000));
    const page = await waitForPageTarget(cdpPort, 5000);
    cdp = createCdpSession(page.webSocketDebuggerUrl);
    await cdp.ready;

    const nav = await cdp.send("Page.navigate", { url: srv.url });
    if (nav?.errorText) {
      throw new Error(`Page.navigate failed: ${nav.errorText}`);
    }
    const report = await srv.waitForReport(timeoutMs);
    return { transportUsed: "http", cspPolicy: HTTP_CSP_HEADER, browserReport: report };
  } finally {
    if (cdp) cdp.close();
    if (proc && !proc.killed) {
      try {
        proc.kill("SIGKILL");
      } catch {}
    }
    try {
      if (typeof srv.server.closeAllConnections === "function") {
        srv.server.closeAllConnections();
      }
    } catch {}
    await Promise.race([srv.close(), new Promise((r) => setTimeout(r, 500))]);
    try {
      rmSync(userDataDir, { recursive: true, force: true });
    } catch {}
  }
}

export function validateSqliteSplitArtifact(
  splitDir,
  { expectedWasmSha256 = null, requireManifest = false } = {},
) {
  if (!splitDir || typeof splitDir !== "string" || !existsSync(splitDir)) {
    return {
      ok: false,
      reason: "split_dir_missing",
      splitDir: splitDir ? path.resolve(splitDir) : null,
      manifestPath: null,
      verifiedFiles: 0,
      treeSha256: null,
      wasmSha256: null,
      staticAudit: auditSplitDirForBrowser(splitDir || ""),
    };
  }
  const absDir = path.resolve(splitDir);
  if (!statSync(absDir).isDirectory()) {
    return {
      ok: false,
      reason: "split_dir_not_directory",
      splitDir: absDir,
      manifestPath: null,
      verifiedFiles: 0,
      treeSha256: null,
      wasmSha256: null,
      staticAudit: auditSplitDirForBrowser(absDir),
    };
  }
  for (const requiredFile of ["index.mjs", "w2m_meta.json"]) {
    const reqPath = path.join(absDir, requiredFile);
    if (!existsSync(reqPath) || !statSync(reqPath).isFile()) {
      return {
        ok: false,
        reason: `missing_required_file:${requiredFile}`,
        splitDir: absDir,
        manifestPath: null,
        verifiedFiles: 0,
        treeSha256: null,
        wasmSha256: null,
        staticAudit: auditSplitDirForBrowser(absDir),
      };
    }
  }
  try {
    JSON.parse(readFileSync(path.join(absDir, "w2m_meta.json"), "utf8"));
  } catch (err) {
    return {
      ok: false,
      reason: `invalid_meta_json:${err && err.message ? err.message : String(err)}`,
      splitDir: absDir,
      manifestPath: null,
      verifiedFiles: 0,
      treeSha256: null,
      wasmSha256: null,
      staticAudit: auditSplitDirForBrowser(absDir),
    };
  }

  // Verify index.mjs syntax and all chunk_*.mjs imports referenced by index.mjs.
  const indexPath = path.join(absDir, "index.mjs");
  const idxSyntax = verifyJsSyntax(indexPath);
  if (!idxSyntax.ok) {
    return {
      ok: false,
      reason: `invalid_index_syntax:${idxSyntax.reason}`,
      splitDir: absDir,
      manifestPath: null,
      verifiedFiles: 0,
      treeSha256: null,
      wasmSha256: null,
      staticAudit: auditSplitDirForBrowser(absDir),
    };
  }
  const indexText = readFileSync(indexPath, "utf8");
  const referencedChunks = new Set();
  for (const match of indexText.matchAll(/['"]\.\/(chunk_[^'"]+\.mjs)['"]/g)) {
    referencedChunks.add(match[1]);
  }
  for (const chunkFile of referencedChunks) {
    const chunkPath = path.join(absDir, chunkFile);
    if (!existsSync(chunkPath) || !statSync(chunkPath).isFile()) {
      return {
        ok: false,
        reason: `missing_referenced_chunk:${chunkFile}`,
        splitDir: absDir,
        manifestPath: null,
        verifiedFiles: 0,
        treeSha256: null,
        wasmSha256: null,
        staticAudit: auditSplitDirForBrowser(absDir),
      };
    }
    const chunkSyntax = verifyJsSyntax(chunkPath);
    if (!chunkSyntax.ok) {
      return {
        ok: false,
        reason: `invalid_chunk_syntax:${chunkFile}:${chunkSyntax.reason}`,
        splitDir: absDir,
        manifestPath: null,
        verifiedFiles: 0,
        treeSha256: null,
        wasmSha256: null,
        staticAudit: auditSplitDirForBrowser(absDir),
      };
    }
  }

  const staticAudit = auditSplitDirForBrowser(absDir);
  if (!staticAudit.ok) {
    return {
      ok: false,
      reason: "static_browser_audit_failed",
      splitDir: absDir,
      manifestPath: null,
      verifiedFiles: 0,
      treeSha256: null,
      wasmSha256: null,
      staticAudit,
    };
  }

  const manifestCandidates = [
    path.join(path.dirname(absDir), "manifests", "split-esm.manifest.json"),
    path.join(absDir, "split-esm.manifest.json"),
    path.join(absDir, "w2m_manifest.json"),
  ];
  const manifestPath = manifestCandidates.find((p) => existsSync(p)) || null;
  if (requireManifest && !manifestPath) {
    return {
      ok: false,
      reason: "missing_artifact_manifest",
      splitDir: absDir,
      manifestPath: null,
      verifiedFiles: 0,
      treeSha256: null,
      wasmSha256: null,
      staticAudit,
    };
  }
  if (expectedWasmSha256 && !manifestPath) {
    return {
      ok: false,
      reason: "wasm_sha256_unverifiable_without_manifest",
      splitDir: absDir,
      manifestPath: null,
      verifiedFiles: 0,
      treeSha256: null,
      wasmSha256: null,
      staticAudit,
    };
  }

  let verifiedFiles = 0;
  let treeSha256 = null;
  let wasmSha256 = null;

  if (manifestPath) {
    let manifest;
    try {
      manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
    } catch (err) {
      return {
        ok: false,
        reason: `invalid_manifest_json:${err && err.message ? err.message : String(err)}`,
        splitDir: absDir,
        manifestPath,
        verifiedFiles: 0,
        treeSha256: null,
        wasmSha256: null,
        staticAudit,
      };
    }

    const structCheck = validateManifestStructure(manifest, "split-esm");
    if (!structCheck.ok) {
      return {
        ok: false,
        reason: `invalid_artifact_manifest:${structCheck.reason}`,
        splitDir: absDir,
        manifestPath,
        verifiedFiles: 0,
        treeSha256: null,
        wasmSha256: null,
        staticAudit,
      };
    }

    if (
      manifest.artifacts.file_count === 0 ||
      (Array.isArray(manifest.artifacts.files) && manifest.artifacts.files.length === 0)
    ) {
      return {
        ok: false,
        reason: "empty_artifact_manifest_files",
        splitDir: absDir,
        manifestPath,
        verifiedFiles: 0,
        treeSha256: null,
        wasmSha256: null,
        staticAudit,
      };
    }

    wasmSha256 = manifest.input.wasm_sha256;
    if (expectedWasmSha256 && wasmSha256 !== expectedWasmSha256) {
      return {
        ok: false,
        reason: `wasm_sha256_mismatch:actual=${String(wasmSha256)} expected=${expectedWasmSha256}`,
        splitDir: absDir,
        manifestPath,
        verifiedFiles: 0,
        treeSha256: null,
        wasmSha256,
        staticAudit,
      };
    }

    const contract = STAGE_CONTRACTS["split-esm"];
    const reqKeys = new Set([
      ...contract.requiredFiles,
      ...Object.keys(manifest.artifacts.required_files),
    ]);
    for (const rel of reqKeys) {
      const expectedHash = manifest.artifacts.required_files[rel];
      if (typeof expectedHash !== "string" || !SHA256_RE.test(expectedHash)) {
        return {
          ok: false,
          reason: `missing_required_artifact_hash:${rel}`,
          splitDir: absDir,
          manifestPath,
          verifiedFiles,
          treeSha256: null,
          wasmSha256,
          staticAudit,
        };
      }
      const target = path.join(absDir, rel);
      if (!existsSync(target) || !statSync(target).isFile()) {
        return {
          ok: false,
          reason: `missing_manifest_file:${rel}`,
          splitDir: absDir,
          manifestPath,
          verifiedFiles,
          treeSha256: null,
          wasmSha256,
          staticAudit,
        };
      }
      const actualHash = crypto.createHash("sha256").update(readFileSync(target)).digest("hex");
      if (actualHash !== expectedHash) {
        return {
          ok: false,
          reason: `artifact_hash_mismatch:${rel}`,
          splitDir: absDir,
          manifestPath,
          verifiedFiles,
          treeSha256: null,
          wasmSha256,
          staticAudit,
        };
      }
    }

    let current;
    try {
      current = hashDirectoryTree(absDir, { stage: "split-esm" });
    } catch (err) {
      return {
        ok: false,
        reason: `hash_directory_tree_failed:${err && err.message ? err.message : String(err)}`,
        splitDir: absDir,
        manifestPath,
        verifiedFiles: 0,
        treeSha256: null,
        wasmSha256,
        staticAudit,
      };
    }

    if (current.file_count === 0) {
      return {
        ok: false,
        reason: "empty_split_artifact_tree",
        splitDir: absDir,
        manifestPath,
        verifiedFiles: 0,
        treeSha256: current.tree_sha256,
        wasmSha256,
        staticAudit,
      };
    }
    if (current.tree_sha256 !== manifest.artifacts.tree_sha256) {
      return {
        ok: false,
        reason: `artifact_tree_hash_mismatch:actual=${current.tree_sha256} expected=${manifest.artifacts.tree_sha256}`,
        splitDir: absDir,
        manifestPath,
        verifiedFiles: 0,
        treeSha256: current.tree_sha256,
        wasmSha256,
        staticAudit,
      };
    }
    if (current.file_count !== manifest.artifacts.file_count) {
      return {
        ok: false,
        reason: `artifact_file_count_mismatch:actual=${current.file_count} expected=${manifest.artifacts.file_count}`,
        splitDir: absDir,
        manifestPath,
        verifiedFiles: 0,
        treeSha256: current.tree_sha256,
        wasmSha256,
        staticAudit,
      };
    }
    if (current.total_bytes !== manifest.artifacts.total_bytes) {
      return {
        ok: false,
        reason: `artifact_total_bytes_mismatch:actual=${current.total_bytes} expected=${manifest.artifacts.total_bytes}`,
        splitDir: absDir,
        manifestPath,
        verifiedFiles: 0,
        treeSha256: current.tree_sha256,
        wasmSha256,
        staticAudit,
      };
    }

    verifiedFiles = current.file_count;
    treeSha256 = current.tree_sha256;
  }

  return {
    ok: true,
    reason: null,
    splitDir: absDir,
    manifestPath,
    verifiedFiles,
    treeSha256,
    wasmSha256,
    staticAudit,
  };
}

export async function runBrowserSqliteSql({
  splitDir,
  transport = "auto",
  timeoutMs = 30000,
  tmpRoot = os.tmpdir(),
  requireQualification = process.env.UNWASM_REQUIRE_QUALIFICATION === "1",
  expectedWasmSha256 = process.env.UNWASM_SQLITE3_WASM_SHA256 || null,
  requireManifest = false,
  detectEnginesFn = detectBrowserEngines,
} = {}) {
  const effectiveRequireManifest = Boolean(requireManifest || requireQualification);
  if (
    requireQualification &&
    (typeof expectedWasmSha256 !== "string" || !SHA256_RE.test(expectedWasmSha256))
  ) {
    const engines = detectEnginesFn();
    return {
      ok: false,
      skipped: false,
      status: "FAIL",
      reason: "qualification_requires_expected_wasm_sha256",
      engines: engines || null,
      artifactValidation: null,
      staticAudit: null,
      browserReport: null,
      assertionSummary: evaluateSqliteAssertionSuite(null, REQUIRED_SQLITE_ASSERTION_IDS),
    };
  }
  const artifactValidation = validateSqliteSplitArtifact(splitDir, {
    expectedWasmSha256,
    requireManifest: effectiveRequireManifest,
  });
  const staticAudit = artifactValidation.staticAudit;
  const engines = detectEnginesFn();
  if (!artifactValidation.ok) {
    return {
      ok: false,
      skipped: false,
      status: "FAIL",
      reason: artifactValidation.reason,
      engines: engines || null,
      artifactValidation,
      staticAudit,
      browserReport: null,
      assertionSummary: evaluateSqliteAssertionSuite(null, REQUIRED_SQLITE_ASSERTION_IDS),
    };
  }
  if (!engines || !engines.chromium || !engines.chromium.installed) {
    return {
      ok: false,
      skipped: !requireQualification,
      status: requireQualification ? "FAIL" : "SKIP",
      reason: requireQualification
        ? "qualification_requires_chromium"
        : "Chromium not installed",
      engines: engines || null,
      artifactValidation,
      staticAudit,
      browserReport: null,
      assertionSummary: evaluateSqliteAssertionSuite(null, REQUIRED_SQLITE_ASSERTION_IDS),
    };
  }

  let res = null;
  let fallbackReason = null;
  const execPath = engines.chromium.execPath || engines.chromium.path;
  if (transport === "http") {
    res = await runViaHttp({ execPath, splitDir, timeoutMs, tmpRoot });
  } else if (transport === "cdp-file") {
    res = await runViaCdpFile({ execPath, splitDir, timeoutMs, tmpRoot });
  } else {
    try {
      res = await runViaHttp({ execPath, splitDir, timeoutMs, tmpRoot });
    } catch (err) {
      fallbackReason = String(err && err.message ? err.message : err);
      res = await runViaCdpFile({ execPath, splitDir, timeoutMs, tmpRoot });
    }
  }

  const report = res.browserReport;
  const sourceAssertions =
    report && Array.isArray(report.assertionEntries)
      ? report.assertionEntries
      : report
        ? report.assertions
        : null;
  const assertionSummary = evaluateSqliteAssertionSuite(
    sourceAssertions,
    REQUIRED_SQLITE_ASSERTION_IDS,
  );
  const int64Validation = validateInt64BigIntResults(
    report?.assertions?.int64BigInt?.cases,
    EXPECTED_BIGINT_VALUES,
  );
  const hasRuntimeErrors =
    Boolean(report?.error) ||
    (report?.consoleErrorCount ?? 0) > 0 ||
    (report?.pageErrorCount ?? 0) > 0;
  const wasmDisabledOk =
    report?.webassemblyBeforeImport === "undefined" &&
    report?.webassemblyAfterExec === "undefined" &&
    report?.webassemblyDisabled === true;

  const ok =
    staticAudit.ok &&
    Boolean(report) &&
    Boolean(report.ok) &&
    assertionSummary.ok &&
    int64Validation.ok &&
    !hasRuntimeErrors &&
    wasmDisabledOk;

  if (report) {
    report.assertionSummary = assertionSummary;
    report.ok = ok && staticAudit.ok;
  }

  return {
    ok,
    skipped: false,
    status: ok ? "PASS" : "FAIL",
    transportUsed: res.transportUsed,
    fallbackReason,
    cspPolicy: res.cspPolicy,
    engines,
    artifactValidation,
    staticAudit,
    assertionSummary,
    int64Validation,
    browserReport: report,
  };
}

function parseCliArgs(argv) {
  const out = {
    splitDir: process.env.UNWASM_SQLITE3_SPLIT_DIR || null,
    transport: "auto",
    timeoutMs: 30000,
    outPath: null,
    requireQualification: process.env.UNWASM_REQUIRE_QUALIFICATION === "1",
    expectedWasmSha256: process.env.UNWASM_SQLITE3_WASM_SHA256 || null,
    requireManifest: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--split-dir") out.splitDir = argv[++i];
    else if (a === "--transport") out.transport = argv[++i];
    else if (a === "--timeout-ms") out.timeoutMs = Number(argv[++i]);
    else if (a === "--out") out.outPath = argv[++i];
    else if (a === "--require-qualification") out.requireQualification = true;
    else if (a === "--expected-wasm-sha256") out.expectedWasmSha256 = argv[++i];
    else if (a === "--require-manifest") out.requireManifest = true;
  }
  return out;
}

if (process.argv[1] && path.resolve(process.argv[1]) === __filename) {
  const args = parseCliArgs(process.argv.slice(2));
  if (!args.splitDir) {
    console.error("Usage: node tools/phase28/browser_sqlite_sql.mjs --split-dir <dir> [--transport auto|http|cdp-file] [--timeout-ms 30000] [--require-qualification] [--require-manifest] [--expected-wasm-sha256 <hex>] [--out <report.json>]");
    process.exit(1);
  }
  runBrowserSqliteSql({
    splitDir: args.splitDir,
    transport: args.transport,
    timeoutMs: args.timeoutMs,
    requireQualification: args.requireQualification,
    expectedWasmSha256: args.expectedWasmSha256,
    requireManifest: args.requireManifest,
  })
    .then((report) => {
      const json = JSON.stringify(report, null, 2);
      if (args.outPath) {
        mkdirSync(path.dirname(path.resolve(args.outPath)), { recursive: true });
        writeFileSync(args.outPath, json, "utf8");
      }
      console.log(json);
      if (!report.ok) process.exit(1);
    })
    .catch((err) => {
      console.error(err && err.stack ? err.stack : String(err));
      process.exit(1);
    });
}
