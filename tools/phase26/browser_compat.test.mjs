import assert from "node:assert/strict";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";
import {
  HTTP_CSP_HEADER,
  auditJsSourceForBrowser,
  auditSplitDirForBrowser,
  detectBrowserEngines,
  runInHeadlessChromium,
  startBrowserHarnessServer,
} from "./browser_compat.mjs";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const SQLITE_SPLIT_DIR = "/tmp/unwasm_p26/tmp_g/sqlite3-split";

test("static audit rejects Node-only APIs, WebAssembly, and CSP-unsafe eval", () => {
  const cases = [
    ["node:fs import", `import { readFileSync } from "node:fs";`, "node_import"],
    ["dynamic node: import", `const m = await import('node:path');`, "node_dynamic_import"],
    ["process.env", `export const x = process.env.HOME;`, "process_ref"],
    ["Buffer.from", `export const b = Buffer.from("hi");`, "buffer_ref"],
    ["WebAssembly ref", `export const w = WebAssembly.compile(new Uint8Array());`, "webassembly_ref"],
    ["CommonJS require", `const fs = require("fs");`, "require_call"],
    ["eval()", `export const v = eval("1+1");`, "eval_call"],
    ["new Function()", `export const fn = new Function("return 1");`, "new_function"],
  ];

  for (const [label, src, expectedId] of cases) {
    const res = auditJsSourceForBrowser(src, "bad.mjs");
    assert.equal(res.ok, false, `Expected ${label} to fail static audit`);
    assert.ok(
      res.findings.some((f) => f.id === expectedId),
      `Expected finding ${expectedId} for ${label}, got ${JSON.stringify(res.findings)}`,
    );
  }
});

test("static audit accepts clean browser-compatible ESM", () => {
  const clean = `
    export function add(a, b) { return (a + b) | 0; }
    export function makeMem(n) { return new DataView(new Uint8Array(n).buffer); }
    export function decodeUtf8(bytes) { return new TextDecoder().decode(bytes); }
  `;
  const res = auditJsSourceForBrowser(clean, "clean.mjs");
  assert.equal(res.ok, true);
  assert.equal(res.findings.length, 0);
});

test("auditSplitDirForBrowser passes clean dir and fails poisoned dir", () => {
  const tmp = mkdtempSync(path.join(os.tmpdir(), "unwasm-audit-"));
  try {
    writeFileSync(path.join(tmp, "index.mjs"), `export const ok = 42;\n`, "utf8");
    const good = auditSplitDirForBrowser(tmp);
    assert.equal(good.ok, true);
    assert.equal(good.filesScanned, 1);

    writeFileSync(path.join(tmp, "chunk_000.mjs"), `export const b = Buffer.from([1,2]);\n`, "utf8");
    const bad = auditSplitDirForBrowser(tmp);
    assert.equal(bad.ok, false);
    assert.equal(bad.filesScanned, 2);
    assert.ok(bad.findings.some((f) => f.id === "buffer_ref" && f.file === "chunk_000.mjs"));
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("detectBrowserEngines reports honest structure for chromium, firefox, webkit", () => {
  const engines = detectBrowserEngines();
  for (const name of ["chromium", "firefox", "webkit"]) {
    assert.equal(typeof engines[name].installed, "boolean");
    if (!engines[name].installed) {
      assert.equal(engines[name].path, null);
    }
  }
});

test("HTTP harness server enforces strict CSP without unsafe-eval, sets JS MIME type, blocks traversal, accepts POST /report", async () => {
  const tmp = mkdtempSync(path.join(os.tmpdir(), "unwasm-http-"));
  const srv = await startBrowserHarnessServer({ splitDir: tmp, mode: "custom" });
  try {
    writeFileSync(path.join(tmp, "index.mjs"), `export function runBrowserTest() { return { sum: 40 + 2 }; }\n`, "utf8");

    // 1. HTML + strict CSP
    const htmlRes = await fetch(srv.url);
    assert.equal(htmlRes.status, 200);
    const csp = htmlRes.headers.get("content-security-policy") || "";
    assert.equal(csp, HTTP_CSP_HEADER);
    assert.ok(!csp.includes("unsafe-eval"), "CSP must not allow unsafe-eval");
    assert.ok(!csp.includes("unsafe-inline"), "CSP must not allow unsafe-inline");

    // 2. ESM Content-Type
    const jsRes = await fetch(`${srv.url}split/index.mjs`);
    assert.equal(jsRes.status, 200);
    assert.match(jsRes.headers.get("content-type") || "", /^application\/javascript/);

    // 3. Path traversal blocked
    const travRes = await fetch(`${srv.url}split/..%2F..%2Fetc%2Fpasswd`);
    assert.equal(travRes.status, 403);

    // 4. POST /report delivery
    const payload = { ok: true, webassemblyDisabled: true, sum: 42 };
    const postRes = await fetch(`${srv.url}report`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(payload),
    });
    assert.equal(postRes.status, 200);
    const received = await srv.waitForReport(2000);
    assert.deepEqual(received, payload);
  } finally {
    await srv.close();
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("headless Chromium executes clean Pure-JS ESM with WebAssembly disabled", async (t) => {
  const engines = detectBrowserEngines();
  if (!engines.chromium.installed) {
    t.skip("No Chromium binary installed on this host");
    return;
  }

  const tmpRoot = existsSync("/tmp/unwasm_p26/tmp_g") ? "/tmp/unwasm_p26/tmp_g" : os.tmpdir();
  const splitDir = mkdtempSync(path.join(tmpRoot, "unwasm-custom-esm-"));
  try {
    writeFileSync(
      path.join(splitDir, "index.mjs"),
      `export function runBrowserTest() {
        const buf = new Uint8Array([10, 20, 12]);
        const dv = new DataView(buf.buffer);
        return {
          answer: dv.getUint8(0) + dv.getUint8(1) + dv.getUint8(2),
          hasProcess: typeof globalThis.process !== "undefined",
          hasBuffer: typeof globalThis.Buffer !== "undefined",
        };
      }\n`,
      "utf8",
    );

    const res = await runInHeadlessChromium({
      splitDir,
      mode: "custom",
      transport: "auto",
      timeoutMs: 15000,
    });
    assert.equal(res.ok, true, `Browser run failed: ${JSON.stringify(res, null, 2)}`);
    assert.equal(res.engineStatus.chromium, "PASS");
    assert.equal(res.staticAudit.ok, true);
    assert.equal(res.browserReport.webassemblyDisabled, true);
    assert.equal(res.browserReport.webassemblyBeforeImport, "undefined");
    assert.equal(res.browserReport.webassemblyAfterExec, "undefined");
    assert.equal(res.browserReport.consoleErrorCount, 0);
    assert.equal(res.browserReport.pageErrorCount, 0);
    assert.deepEqual(res.browserReport.results, {
      answer: 42,
      hasProcess: false,
      hasBuffer: false,
    });
    if (!engines.firefox.installed) assert.equal(res.engineStatus.firefox, "NOT_INSTALLED");
    if (!engines.webkit.installed) assert.equal(res.engineStatus.webkit, "NOT_INSTALLED");
  } finally {
    rmSync(splitDir, { recursive: true, force: true });
  }
});

test("headless Chromium executes unwasm-transpiled sqlite3.wasm Pure-JS with WebAssembly disabled", async (t) => {
  const engines = detectBrowserEngines();
  if (!engines.chromium.installed) {
    t.skip("No Chromium binary installed on this host");
    return;
  }
  if (!existsSync(path.join(SQLITE_SPLIT_DIR, "index.mjs"))) {
    t.skip(`Prebuilt sqlite3 split dir not found at ${SQLITE_SPLIT_DIR}`);
    return;
  }

  const res = await runInHeadlessChromium({
    splitDir: SQLITE_SPLIT_DIR,
    mode: "sqlite3",
    transport: "auto",
    timeoutMs: 30000,
  });
  assert.equal(res.ok, true, `SQLite browser run failed: ${JSON.stringify(res, null, 2)}`);
  assert.equal(res.engineStatus.chromium, "PASS");
  assert.equal(res.staticAudit.ok, true);
  assert.equal(res.staticAudit.filesScanned, 12);
  assert.equal(res.browserReport.webassemblyDisabled, true);
  assert.equal(res.browserReport.webassemblyBeforeImport, "undefined");
  assert.equal(res.browserReport.webassemblyAfterExec, "undefined");
  assert.equal(res.browserReport.consoleErrorCount, 0);
  assert.equal(res.browserReport.pageErrorCount, 0);
  assert.equal(res.browserReport.results.libversion, "3.55.0");
  assert.equal(res.browserReport.results.libversionNumber, 3055000);
  assert.equal(res.browserReport.results.initRc, 0);
  assert.equal(res.browserReport.results.mallocRoundTripOk, true);
});
