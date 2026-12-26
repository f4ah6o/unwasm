// Phase 29 tests: Chromium Pure-JS DuckDB Feasibility & Minimal Host Adapter
// Run with: node --test tools/phase29/browser_duckdb_sql.test.mjs

import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  DUCKDB_BROWSER_BLOCKERS,
  DUCKDB_NODE_DEPENDENCIES,
  PureJsException,
  PureJsGlobal,
  PureJsMemory,
  PureJsTag,
  auditDuckDbBrowserDependencies,
  createBrowserDuckDbHostAdapter,
  runBrowserDuckDbProbe,
} from "./browser_duckdb_sql.mjs";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

test("browser_duckdb_sql.mjs avoids Node 20+ import.meta.dirname for Node 18 compatibility", () => {
  const src = readFileSync(path.join(__dirname, "browser_duckdb_sql.mjs"), "utf8");
  assert.equal(src.includes("import.meta." + "dirname"), false);
});

test("PureJsMemory, PureJsTag, PureJsGlobal, and PureJsException work with WebAssembly undefined", () => {
  const saved = globalThis.WebAssembly;
  try {
    Object.defineProperty(globalThis, "WebAssembly", {
      value: undefined,
      configurable: true,
      writable: true,
    });
    const adapter = createBrowserDuckDbHostAdapter({ initialPages: 2, maxPages: 4 });
    assert.equal(adapter.webassemblyDisabled, true);
    assert.ok(adapter.memory instanceof PureJsMemory);
    assert.equal(adapter.memory.buffer.byteLength, 2 * 65536);

    new Uint8Array(adapter.memory.buffer)[0] = 0xab;
    const prevPages = adapter.memory.grow(1);
    assert.equal(prevPages, 2);
    assert.equal(adapter.memory.buffer.byteLength, 3 * 65536);
    assert.equal(new Uint8Array(adapter.memory.buffer)[0], 0xab);
    assert.throws(() => adapter.memory.grow(2), RangeError);

    const tag = adapter.createTag({ parameters: ["i32"] });
    const otherTag = new PureJsTag({ parameters: ["i32"] });
    const exc = adapter.createException(tag, [42]);
    assert.ok(exc instanceof PureJsException);
    assert.equal(exc.is(tag), true);
    assert.equal(exc.is(otherTag), false);
    assert.equal(exc.getArg(tag, 0), 42);
    assert.throws(() => exc.getArg(otherTag, 0), TypeError);

    const gMut = adapter.createGlobal({ value: "i32", mutable: true }, 10);
    gMut.value = 20;
    assert.equal(gMut.value, 20);
    const gConst = new PureJsGlobal({ value: "i32", mutable: false }, 5);
    assert.throws(() => {
      gConst.value = 6;
    }, TypeError);
  } finally {
    Object.defineProperty(globalThis, "WebAssembly", {
      value: saved,
      configurable: true,
      writable: true,
    });
  }
});

test("auditDuckDbBrowserDependencies identifies real repo WebAssembly/Node blockers", () => {
  const audit = auditDuckDbBrowserDependencies();
  assert.equal(audit.ok, false);
  assert.equal(audit.status, "BLOCKED");
  assert.equal(audit.stageReached, "browser-bundle-and-csp-gate");
  assert.ok(audit.findings.length >= 2);
  assert.ok(DUCKDB_NODE_DEPENDENCIES.length >= 6);
  assert.ok(DUCKDB_BROWSER_BLOCKERS.some((b) => b.severity === "strict-csp-blocker"));
});

test("runBrowserDuckDbProbe skips cleanly when UNWASM_DUCKDB_SPLIT_DIR is absent", () => {
  const res = runBrowserDuckDbProbe({ splitDir: "/nonexistent/phase29-duckdb-split" });
  assert.equal(res.ok, false);
  assert.equal(res.status, "SKIPPED");
  assert.equal(res.stageReached, "split-dir-missing");
});
