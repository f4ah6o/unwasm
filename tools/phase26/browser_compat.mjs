#!/usr/bin/env node
// Phase 26 Browser Execution & Compatibility Harness (Agent G)
//
// Verifies that unwasm-generated Pure-JS split-ESM modules execute genuinely
// in a real headless browser (Chromium) with:
//   - globalThis.WebAssembly deleted/disabled BEFORE importing generated JS
//   - zero Node.js-only APIs (static audit for node:*, require(), process.*, Buffer.*, WebAssembly, eval, new Function)
//   - valid ESM (served over HTTP with Content-Type: application/javascript, or loaded via file:// + CDP)
//   - strict CSP without 'unsafe-eval' or 'unsafe-inline'
//   - zero console errors and zero uncaught page errors
//   - structured JSON report via POST /report (http mode) or CDP Runtime.evaluate (cdp-file mode)
//   - accurate multi-engine availability audit (chromium, firefox, webkit)
//
// Zero external npm packages required. Compatible with Node 18+ and Node 24.
//
// Usage:
//   node tools/phase26/browser_compat.mjs --split-dir <dir> [--transport auto|http|cdp-file] [--timeout-ms 30000] [--out <report.json>]

import { spawn, spawnSync } from "node:child_process";
import crypto from "node:crypto";
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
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

const __dirname = path.dirname(fileURLToPath(import.meta.url));

export const HTTP_CSP_HEADER = "default-src 'self'; script-src 'self'; connect-src 'self'";
export const FILE_CSP_META = "default-src 'self' file:; script-src 'self' file:; connect-src 'self' file:";

/**
 * Static browser-compatibility patterns that must NOT appear in generated
 * unwasm Pure-JS ESM chunks.
 */
export const FORBIDDEN_BROWSER_PATTERNS = [
  { id: "node_import", label: "node:* module import", regex: /\bfrom\s+["']node:/g },
  { id: "node_dynamic_import", label: "dynamic import('node:*')", regex: /\bimport\s*\(\s*["']node:/g },
  { id: "require_call", label: "CommonJS require()", regex: /\brequire\s*\(/g },
  { id: "process_ref", label: "Node process.* reference", regex: /\bprocess\./g },
  { id: "buffer_ref", label: "Node Buffer.* reference", regex: /\bBuffer\./g },
  { id: "webassembly_ref", label: "WebAssembly global reference", regex: /\bWebAssembly\b/g },
  { id: "eval_call", label: "eval() call (CSP unsafe-eval)", regex: /\beval\s*\(/g },
  { id: "new_function", label: "new Function() call (CSP unsafe-eval)", regex: /\bnew\s+Function\s*\(/g },
];

/**
 * Audit JS source string for forbidden Node-only / WebAssembly / CSP-unsafe patterns.
 */
export function auditJsSourceForBrowser(source, fileName = "<inline>") {
  const findings = [];
  for (const pat of FORBIDDEN_BROWSER_PATTERNS) {
    pat.regex.lastIndex = 0;
    const matches = source.match(pat.regex);
    if (matches && matches.length > 0) {
      findings.push({
        id: pat.id,
        label: pat.label,
        file: fileName,
        count: matches.length,
        sample: matches[0],
      });
    }
  }
  return { ok: findings.length === 0, findings };
}

/**
 * Audit all .mjs / .js files in a split-ESM output directory.
 */
export function auditSplitDirForBrowser(splitDir) {
  if (!existsSync(splitDir)) {
    return {
      ok: false,
      filesScanned: 0,
      totalBytes: 0,
      findings: [{ id: "missing_dir", label: "split dir not found", file: splitDir, count: 1, sample: splitDir }],
      perFile: [],
    };
  }
  const files = readdirSync(splitDir)
    .filter((f) => f.endsWith(".mjs") || f.endsWith(".js"))
    .sort();
  let totalBytes = 0;
  const allFindings = [];
  const perFile = [];
  for (const f of files) {
    const full = path.join(splitDir, f);
    const st = statSync(full);
    totalBytes += st.size;
    const src = readFileSync(full, "utf8");
    const res = auditJsSourceForBrowser(src, f);
    perFile.push({ file: f, bytes: st.size, ok: res.ok, findingsCount: res.findings.length });
    allFindings.push(...res.findings);
  }
  return {
    ok: allFindings.length === 0,
    filesScanned: files.length,
    totalBytes,
    findings: allFindings,
    perFile,
  };
}

function probeBinary(candidates) {
  for (const name of candidates) {
    const w = spawnSync("which", [name], { encoding: "utf8" });
    if (w.status === 0 && w.stdout.trim()) {
      const binPath = w.stdout.trim().split("\n")[0];
      const v = spawnSync(binPath, ["--version"], { encoding: "utf8", timeout: 5000 });
      const version = (v.stdout || v.stderr || "").trim().split("\n")[0] || "unknown";
      return { installed: true, binary: name, path: binPath, version };
    }
  }
  return { installed: false, binary: null, path: null, version: null };
}

/**
 * Detect available browser engines on the current host.
 * Reports installed status honestly; uninstalled engines are NOT_INSTALLED.
 */
export function detectBrowserEngines() {
  const chromium = probeBinary(["chromium", "google-chrome", "chromium-browser"]);
  // Prefer /usr/lib/chromium/chromium directly if available to avoid wrapper overhead.
  if (chromium.installed && existsSync("/usr/lib/chromium/chromium")) {
    chromium.execPath = "/usr/lib/chromium/chromium";
  } else {
    chromium.execPath = chromium.path;
  }
  return {
    chromium,
    firefox: probeBinary(["firefox", "firefox-esr"]),
    webkit: probeBinary(["webkit", "epiphany", "MiniBrowser"]),
  };
}

/**
 * Pure-browser Wasm-free runtime builder served as `runtime.mjs`.
 */
export const BROWSER_RUNTIME_MJS = `// Pure-browser Wasm-free runtime builder (generated by tools/phase26/browser_compat.mjs)
export function createRuntimeFromMeta(meta, host, { dataBin = null, memPages = null } = {}) {
  const initPages = memPages ?? meta.memInitial ?? meta.memInitialPages ?? meta.mem_init_pages ?? 1;
  const maxPages = meta.memMax ?? meta.memMaxPages ?? meta.mem_max_pages ?? Math.max(initPages, 65536);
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

  const globalsInit = meta.globalsInit || meta.globals_init || {};
  const globalsTypes = meta.globalsTypes || meta.globals_types || {};
  for (const [g, v] of Object.entries(globalsInit)) {
    const gtype = globalsTypes[g] || "Int32";
    const s = String(v).replace(/n$/, "");
    rt[g] = gtype === "Int64" ? BigInt(s) : Number(s);
  }

  if (Array.isArray(meta.sigLengths)) {
    meta.sigLengths.forEach((len, idx) => {
      rt["fn_sig_" + idx] = new Array(len);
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

  for (const [sig, slot, hname] of meta.hostAssigns || []) {
    rt[sig][slot] = host[hname];
  }

  if (dataBin) {
    for (const [dst, srcOff, len] of meta.dataWrites || meta.data_writes || []) {
      memData.set(dataBin.subarray(srcOff, srcOff + len), dst);
    }
  }

  return rt;
}
`;

export function buildHarnessHtml({
  title = "unwasm Phase 26 Browser Compat",
  harnessSrc = "/harness.mjs",
  cspMeta = null,
} = {}) {
  const cspTag = cspMeta
    ? `\n  <meta http-equiv="Content-Security-Policy" content="${cspMeta}" />`
    : "";
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <title>${title}</title>${cspTag}
</head>
<body>
  <pre id="status">running...</pre>
  <script type="module" src="${harnessSrc}"></script>
</body>
</html>
`;
}

/**
 * Generates the browser harness ES module.
 * Works under both `http` (POST /report) and `cdp-file` (globalThis.__UNWASM_REPORT__).
 */
export function buildHarnessMjs({
  mode = "sqlite3",
  transport = "http",
  splitBase = "/split",
  runtimePath = "/runtime.mjs",
} = {}) {
  const usePostBack = transport === "http";
  return `// Phase 26 Browser Test Harness (strict CSP, zero WebAssembly, zero Node APIs)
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

// 1. Disable globalThis.WebAssembly BEFORE importing any generated module.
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
  document.title = payload.ok ? "UNWASM_PASS" : "UNWASM_FAIL";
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

async function run() {
  const t0 = performance.now();
  const report = {
    ok: false,
    mode: ${JSON.stringify(mode)},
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
      exec: 0,
      total: 0,
    },
    memory: null,
    results: {},
    consoleErrorCount: 0,
    pageErrorCount: 0,
    consoleErrors: [],
    pageErrors: [],
    error: null,
  };

  try {
    if (webassemblyBeforeImport !== "undefined") {
      throw new Error("Failed to disable globalThis.WebAssembly (typeof=" + webassemblyBeforeImport + ")");
    }

    if (${JSON.stringify(mode)} === "custom") {
      const tLoad0 = performance.now();
      const mod = await import(${JSON.stringify(splitBase + "/index.mjs")});
      report.timingsMs.esmLoad = +(performance.now() - tLoad0).toFixed(3);
      const tExec0 = performance.now();
      const out = typeof mod.runBrowserTest === "function" ? await mod.runBrowserTest() : { loaded: true };
      report.timingsMs.exec = +(performance.now() - tExec0).toFixed(3);
      report.results = out;
      report.ok = true;
    } else {
      const { createRuntimeFromMeta } = await import(${JSON.stringify(runtimePath)});
      const tMeta0 = performance.now();
      const meta = globalThis.__UNWASM_META__
        ? globalThis.__UNWASM_META__
        : await (async () => {
            const metaResp = await fetch(${JSON.stringify(splitBase + "/w2m_meta.json")});
            if (!metaResp.ok) throw new Error("Failed to fetch w2m_meta.json: " + metaResp.status);
            return await metaResp.json();
          })();

      let dataBin = null;
      if (globalThis.__UNWASM_DATA_B64__) {
        const binStr = atob(globalThis.__UNWASM_DATA_B64__);
        const bytes = new Uint8Array(binStr.length);
        for (let i = 0; i < binStr.length; i++) bytes[i] = binStr.charCodeAt(i);
        dataBin = bytes;
      } else {
        const dataResp = await fetch(${JSON.stringify(splitBase + "/data.bin")});
        if (dataResp.ok) {
          dataBin = new Uint8Array(await dataResp.arrayBuffer());
        }
      }
      report.timingsMs.metaFetch = +(performance.now() - tMeta0).toFixed(3);

      const tLoad0 = performance.now();
      const idxMod = await import(${JSON.stringify(splitBase + "/index.mjs")});
      report.timingsMs.esmLoad = +(performance.now() - tLoad0).toFixed(3);

      const tInst0 = performance.now();
      let rtRef = null;
      const host = {};
      for (const [, , hname] of meta.hostAssigns || []) {
        if (hname === "env_emscripten_date_now") {
          host[hname] = () => Date.now();
        } else if (hname === "env_emscripten_get_now") {
          host[hname] = () => performance.now();
        } else if (hname === "env_emscripten_resize_heap") {
          host[hname] = (req) => {
            const mem = rtRef.mem;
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
          };
        } else {
          host[hname] = () => 0;
        }
      }

      const rt = createRuntimeFromMeta(meta, host, {
        dataBin,
        memPages: meta.memInitial || 128,
      });
      rtRef = rt;
      idxMod.registerAll(rt);
      report.timingsMs.instantiate = +(performance.now() - tInst0).toFixed(3);

      const getExport = (name) => {
        const entry = (meta.exportsFn || {})[name];
        return entry ? rt[entry[0]][entry[1]] : null;
      };
      const readCStr = (ptr) => {
        const mem = rt.mem.data;
        let end = ptr >>> 0;
        while (end < mem.length && mem[end] !== 0) end++;
        return new TextDecoder().decode(mem.subarray(ptr >>> 0, end));
      };

      const tExec0 = performance.now();
      if (meta.startCall) {
        rt[meta.startCall[0]][meta.startCall[1]](rt);
      }

      const libversionFn = getExport("sqlite3_libversion");
      const libversionNumberFn = getExport("sqlite3_libversion_number");
      const initFn = getExport("sqlite3_initialize");
      const mallocFn = getExport("sqlite3_malloc");
      const freeFn = getExport("sqlite3_free");

      if (!libversionFn || !libversionNumberFn) {
        throw new Error("Missing sqlite3_libversion / sqlite3_libversion_number exports");
      }

      const verPtr = libversionFn(rt);
      const libversion = readCStr(verPtr);
      const libversionNumber = libversionNumberFn(rt);
      const initRc = initFn ? initFn(rt) : null;

      let mallocRoundTripOk = null;
      if (mallocFn && freeFn) {
        const ptr = mallocFn(rt, 128);
        const testVal = 0x12345678;
        rt.mem.dv.setInt32(ptr >>> 0, testVal, true);
        const readBack = rt.mem.dv.getInt32(ptr >>> 0, true);
        freeFn(rt, ptr);
        mallocRoundTripOk = ptr > 0 && readBack === testVal;
      }

      report.timingsMs.exec = +(performance.now() - tExec0).toFixed(3);
      report.results = {
        moduleName: meta.module || null,
        libversion,
        libversionNumber,
        initRc,
        mallocRoundTripOk,
        chunkCount: Object.keys(idxMod.chunks || {}).length,
        memPages: rt.mem.pages,
        memBytes: rt.mem.byte_len,
      };
      report.ok =
        typeof libversion === "string" &&
        libversion.length > 0 &&
        typeof libversionNumber === "number" &&
        libversionNumber > 0 &&
        (initRc === null || initRc === 0) &&
        (mallocRoundTripOk === null || mallocRoundTripOk === true);
    }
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

function contentTypeFor(filePath) {
  if (filePath.endsWith(".mjs") || filePath.endsWith(".js")) return "application/javascript; charset=utf-8";
  if (filePath.endsWith(".json")) return "application/json; charset=utf-8";
  if (filePath.endsWith(".html")) return "text/html; charset=utf-8";
  if (filePath.endsWith(".bin") || filePath.endsWith(".wasm")) return "application/octet-stream";
  if (filePath.endsWith(".css")) return "text/css; charset=utf-8";
  return "application/octet-stream";
}

/**
 * Starts a local HTTP server serving:
 *   - GET /              -> index.html (strict CSP without unsafe-eval)
 *   - GET /harness.mjs   -> harness module
 *   - GET /runtime.mjs   -> pure-JS runtime module
 *   - GET /split/<file>  -> files from splitDir
 *   - POST /report       -> captures JSON report and resolves `waitForReport`
 */
export async function startBrowserHarnessServer({ splitDir, mode = "sqlite3", harnessMjs = null } = {}) {
  let resolveReport;
  const reportPromise = new Promise((res) => {
    resolveReport = res;
  });

  const resolvedSplit = path.resolve(splitDir);
  const html = buildHarnessHtml();
  const harness = harnessMjs ?? buildHarnessMjs({ mode, transport: "http" });

  const server = http.createServer((req, res) => {
    const reqUrl = new URL(req.url || "/", "http://127.0.0.1");
    const pathname = reqUrl.pathname;

    if (req.method === "POST" && pathname === "/report") {
      const chunks = [];
      req.on("data", (c) => chunks.push(c));
      req.on("end", () => {
        try {
          const body = Buffer.concat(chunks).toString("utf8");
          const parsed = JSON.parse(body);
          res.writeHead(200, { "Content-Type": "application/json" });
          res.end(JSON.stringify({ received: true }));
          resolveReport(parsed);
        } catch (err) {
          res.writeHead(400, { "Content-Type": "application/json" });
          res.end(JSON.stringify({ error: String(err) }));
        }
      });
      return;
    }

    if (req.method !== "GET" && req.method !== "HEAD") {
      res.writeHead(405);
      res.end("Method Not Allowed");
      return;
    }

    if (pathname === "/" || pathname === "/index.html") {
      res.writeHead(200, {
        "Content-Type": "text/html; charset=utf-8",
        "Content-Security-Policy": HTTP_CSP_HEADER,
        "Cache-Control": "no-store",
      });
      res.end(html);
      return;
    }

    if (pathname === "/harness.mjs") {
      res.writeHead(200, {
        "Content-Type": "application/javascript; charset=utf-8",
        "Cache-Control": "no-store",
      });
      res.end(harness);
      return;
    }

    if (pathname === "/runtime.mjs") {
      res.writeHead(200, {
        "Content-Type": "application/javascript; charset=utf-8",
        "Cache-Control": "no-store",
      });
      res.end(BROWSER_RUNTIME_MJS);
      return;
    }

    if (pathname.startsWith("/split/")) {
      let rel;
      try {
        rel = decodeURIComponent(pathname.slice("/split/".length));
      } catch {
        res.writeHead(400, { "Content-Type": "text/plain; charset=utf-8" });
        res.end("Bad Request");
        return;
      }
      const target = path.resolve(resolvedSplit, rel);
      if (!target.startsWith(resolvedSplit + path.sep) && target !== resolvedSplit) {
        res.writeHead(403);
        res.end("Forbidden");
        return;
      }
      if (!existsSync(target) || statSync(target).isDirectory()) {
        res.writeHead(404);
        res.end("Not Found");
        return;
      }
      res.writeHead(200, {
        "Content-Type": contentTypeFor(target),
        "Cache-Control": "no-store",
      });
      res.end(readFileSync(target));
      return;
    }

    res.writeHead(404);
    res.end("Not Found");
  });

  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", resolve);
  });

  const addr = server.address();
  const url = `http://127.0.0.1:${addr.port}/`;
  return {
    server,
    url,
    port: addr.port,
    cspHeader: HTTP_CSP_HEADER,
    waitForReport: (timeoutMs = 30000) =>
      Promise.race([
        reportPromise,
        new Promise((_, reject) =>
          setTimeout(() => reject(new Error(`Timed out after ${timeoutMs}ms waiting for browser POST /report`)), timeoutMs),
        ),
      ]),
    close: () => new Promise((resolve) => server.close(() => resolve())),
  };
}

/**
 * Minimal zero-dependency RFC 6455 WebSocket client for local Chrome DevTools Protocol.
 */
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
    const timer = setTimeout(() => reject(new Error(`Timed out waiting for DevTools port. stderr=${stderrBuf.slice(-500)}`)), timeoutMs);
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
      const page = list.find((t) => t.type === "page" && t.url === "about:blank") || list.find((t) => t.type === "page");
      if (page) return page;
    } catch {}
    await new Promise((r) => setTimeout(r, 50));
  }
  throw new Error("No Chromium page target found");
}

async function runViaCdpFile({ execPath, splitDir, mode, timeoutMs, tmpRoot }) {
  const baseTmp = existsSync(tmpRoot) ? tmpRoot : os.tmpdir();
  const stageDir = mkdtempSync(path.join(baseTmp, "unwasm-cdpfile-"));
  const userDataDir = path.join(stageDir, "udd");
  mkdirSync(userDataDir, { recursive: true });

  // Symlink splitDir inside stageDir so relative ESM imports stay under same directory tree.
  const splitLink = path.join(stageDir, "split");
  symlinkSync(path.resolve(splitDir), splitLink, "dir");

  writeFileSync(path.join(stageDir, "runtime.mjs"), BROWSER_RUNTIME_MJS, "utf8");

  // In file:// mode, Chromium blocks fetch("file://..."), so inject w2m_meta.json & data.bin via a plain CSP-allowed script file.
  const metaPath = path.join(splitDir, "w2m_meta.json");
  const dataPath = path.join(splitDir, "data.bin");
  if (mode !== "custom" && existsSync(metaPath)) {
    const metaJson = readFileSync(metaPath, "utf8");
    const dataB64 = existsSync(dataPath) ? readFileSync(dataPath).toString("base64") : "";
    writeFileSync(
      path.join(stageDir, "preload_data.mjs"),
      `globalThis.__UNWASM_META__ = ${metaJson};\nglobalThis.__UNWASM_DATA_B64__ = ${JSON.stringify(dataB64)};\n`,
      "utf8",
    );
    const baseHarness = buildHarnessMjs({
      mode,
      transport: "cdp-file",
      splitBase: "./split",
      runtimePath: "./runtime.mjs",
    });
    writeFileSync(
      path.join(stageDir, "harness.mjs"),
      `import "./preload_data.mjs";\n${baseHarness}`,
      "utf8",
    );
  } else {
    writeFileSync(
      path.join(stageDir, "harness.mjs"),
      buildHarnessMjs({
        mode,
        transport: "cdp-file",
        splitBase: "./split",
        runtimePath: "./runtime.mjs",
      }),
      "utf8",
    );
  }

  writeFileSync(
    path.join(stageDir, "index.html"),
    buildHarnessHtml({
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
      throw new Error(`Timed out after ${timeoutMs}ms waiting for __UNWASM_REPORT__ (pageErrors=${JSON.stringify(cdpPageErrors)})`);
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

async function runViaHttpPostBack({ execPath, splitDir, mode, timeoutMs, harnessMjs, tmpRoot }) {
  const baseTmp = existsSync(tmpRoot) ? tmpRoot : os.tmpdir();
  const userDataDir = mkdtempSync(path.join(baseTmp, "unwasm-chrome-http-"));
  const srv = await startBrowserHarnessServer({ splitDir, mode, harnessMjs });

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
      const err = new Error(`Page.navigate failed: ${nav.errorText}`);
      err.code = nav.errorText;
      throw err;
    }

    const browserReport = await srv.waitForReport(timeoutMs);
    return { transportUsed: "http", cspPolicy: srv.cspHeader, browserReport };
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
    await srv.close();
    try {
      rmSync(userDataDir, { recursive: true, force: true });
    } catch {}
  }
}

/**
 * Run headless Chromium against a split-ESM artifact.
 * `transport`: "auto" (tries http POST-back, falls back to cdp-file if blocked by policy),
 *              "http", or "cdp-file".
 */
export async function runInHeadlessChromium({
  splitDir,
  mode = "sqlite3",
  transport = "auto",
  timeoutMs = 30000,
  harnessMjs = null,
  tmpRoot = "/tmp/unwasm_p26/tmp_g",
} = {}) {
  const engines = detectBrowserEngines();
  const audit = auditSplitDirForBrowser(splitDir);

  const engineStatus = {
    chromium: engines.chromium.installed ? "PENDING" : "NOT_INSTALLED",
    firefox: engines.firefox.installed ? "NOT_RUN" : "NOT_INSTALLED",
    webkit: engines.webkit.installed ? "NOT_RUN" : "NOT_INSTALLED",
  };

  if (!engines.chromium.installed) {
    return {
      ok: false,
      skipped: true,
      reason: "No Chromium/Chrome binary found on PATH",
      engines,
      engineStatus,
      staticAudit: audit,
      browserReport: null,
    };
  }

  let transportUsed = transport;
  let fallbackReason = null;
  let cspPolicy = null;
  let browserReport = null;
  let runErr = null;

  try {
    if (transport === "http" || transport === "auto") {
      try {
        const res = await runViaHttpPostBack({
          execPath: engines.chromium.execPath,
          splitDir,
          mode,
          timeoutMs,
          harnessMjs,
          tmpRoot,
        });
        transportUsed = res.transportUsed;
        cspPolicy = res.cspPolicy;
        browserReport = res.browserReport;
      } catch (err) {
        if (transport === "auto" && /ERR_BLOCKED_BY_ADMINISTRATOR|ERR_CONNECTION_REFUSED/.test(String(err))) {
          fallbackReason = String(err.code || err.message || err);
          const res = await runViaCdpFile({
            execPath: engines.chromium.execPath,
            splitDir,
            mode,
            timeoutMs,
            tmpRoot,
          });
          transportUsed = res.transportUsed;
          cspPolicy = res.cspPolicy;
          browserReport = res.browserReport;
        } else {
          throw err;
        }
      }
    } else if (transport === "cdp-file") {
      const res = await runViaCdpFile({
        execPath: engines.chromium.execPath,
        splitDir,
        mode,
        timeoutMs,
        tmpRoot,
      });
      transportUsed = res.transportUsed;
      cspPolicy = res.cspPolicy;
      browserReport = res.browserReport;
    } else {
      throw new Error(`Unknown transport: ${transport}`);
    }
    engineStatus.chromium = browserReport && browserReport.ok ? "PASS" : "FAIL";
  } catch (err) {
    runErr = err;
    engineStatus.chromium = "FAIL";
  }

  const ok = Boolean(audit.ok && browserReport && browserReport.ok && !runErr);
  return {
    ok,
    skipped: false,
    reason: runErr ? String(runErr) : null,
    transportUsed,
    fallbackReason,
    cspPolicy,
    engines,
    engineStatus,
    staticAudit: audit,
    browserReport,
  };
}

function parseCliArgs(argv) {
  const opts = {
    splitDir: "/tmp/unwasm_p26/tmp_g/sqlite3-split",
    mode: "sqlite3",
    transport: "auto",
    timeoutMs: 30000,
    out: null,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--split-dir") opts.splitDir = argv[++i];
    else if (a === "--mode") opts.mode = argv[++i];
    else if (a === "--transport") opts.transport = argv[++i];
    else if (a === "--timeout-ms") opts.timeoutMs = Number(argv[++i]);
    else if (a === "--out") opts.out = argv[++i];
    else if (a === "--help" || a === "-h") {
      console.log(
        "Usage: node tools/phase26/browser_compat.mjs [--split-dir <dir>] [--mode sqlite3|custom] [--transport auto|http|cdp-file] [--timeout-ms 30000] [--out <report.json>]",
      );
      process.exit(0);
    } else {
      throw new Error(`Unknown option: ${a}`);
    }
  }
  return opts;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const opts = parseCliArgs(process.argv.slice(2));
  const result = await runInHeadlessChromium(opts);
  const json = JSON.stringify(result, null, 2);
  if (opts.out) {
    mkdirSync(path.dirname(path.resolve(opts.out)), { recursive: true });
    writeFileSync(opts.out, json + "\n", "utf8");
  }
  console.log(json);
  process.exit(result.ok ? 0 : 1);
}
