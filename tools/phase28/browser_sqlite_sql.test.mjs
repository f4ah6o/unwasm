// Phase 28 Agent F tests: Real Browser Pure-JS SQLite SQL Execution
// Run with: node --test tools/phase28/browser_sqlite_sql.test.mjs

import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import test from "node:test";

import {
  EXPECTED_BIGINT_STR,
  EXPECTED_BLOB_BYTES,
  EXPECTED_UTF8_SAMPLE,
  buildSqliteSqlHarnessMjs,
  runBrowserSqliteSql,
} from "./browser_sqlite_sql.mjs";
import { auditJsSourceForBrowser, auditSplitDirForBrowser, detectBrowserEngines } from "../phase26/browser_compat.mjs";

const SPLIT_DIR = process.env.UNWASM_SQLITE3_SPLIT_DIR || "/tmp/unwasm_p28/tmp_f/sqlite3-split";

test("buildSqliteSqlHarnessMjs disables WebAssembly before importing split ESM", () => {
  const src = buildSqliteSqlHarnessMjs({ transport: "cdp-file" });
  const deleteIdx = src.indexOf("delete globalThis.WebAssembly");
  const importIdx = src.indexOf("await import(");
  assert.ok(deleteIdx > 0, "harness must delete globalThis.WebAssembly");
  assert.ok(importIdx > deleteIdx, "WebAssembly deletion must happen before dynamic import()");
  assert.ok(src.includes("sqlite3_prepare_v2"));
  assert.ok(src.includes("sqlite3_bind_blob"));
  assert.ok(src.includes("sqlite3_bind_int64"));
  assert.ok(src.includes("sqlite3_column_blob"));
  assert.ok(src.includes("sqlite3_column_bytes"));
  assert.ok(src.includes("sqlite3_errmsg"));
  assert.ok(!src.includes("import.meta.dirname"), "must never use import.meta.dirname");

  // Ensure the harness itself doesn't contain forbidden Node-only APIs
  const audit = auditJsSourceForBrowser(src, "harness.mjs");
  const nonWasmFindings = audit.findings.filter((f) => f.id !== "webassembly_ref");
  assert.equal(nonWasmFindings.length, 0, `unexpected non-Wasm findings: ${JSON.stringify(nonWasmFindings)}`);
});

test("static browser-compatibility audit passes on sqlite3 split ESM", (t) => {
  if (!existsSync(SPLIT_DIR)) {
    t.skip(`split dir not found: ${SPLIT_DIR}`);
    return;
  }
  const audit = auditSplitDirForBrowser(SPLIT_DIR);
  assert.equal(audit.ok, true, `static audit failed: ${JSON.stringify(audit.findings)}`);
  assert.ok(audit.filesScanned >= 12);
  assert.equal(audit.findings.length, 0);
});

test("headless Chromium executes full real SQLite SQL workload with WebAssembly undefined", async (t) => {
  if (!existsSync(SPLIT_DIR)) {
    t.skip(`split dir not found: ${SPLIT_DIR}`);
    return;
  }
  const engines = detectBrowserEngines();
  if (!engines.chromium.installed) {
    t.skip("Chromium not installed");
    return;
  }

  const res = await runBrowserSqliteSql({
    splitDir: SPLIT_DIR,
    transport: "auto",
    timeoutMs: 25000,
  });

  assert.equal(res.skipped, false);
  assert.equal(res.staticAudit.ok, true);
  assert.ok(res.browserReport, "browserReport must be present");
  assert.equal(res.ok, true, `browser SQL run failed: ${JSON.stringify(res.browserReport, null, 2)}`);

  const r = res.browserReport;
  assert.equal(r.webassemblyBeforeImport, "undefined");
  assert.equal(r.webassemblyAfterExec, "undefined");
  assert.equal(r.webassemblyDisabled, true);
  assert.equal(r.cspEnforced, true);
  assert.ok(!res.cspPolicy.includes("unsafe-eval"), "CSP must not allow unsafe-eval");
  assert.ok(!res.cspPolicy.includes("unsafe-inline"), "CSP must not allow unsafe-inline");
  assert.equal(r.consoleErrorCount, 0, `console errors: ${JSON.stringify(r.consoleErrors)}`);
  assert.equal(r.pageErrorCount, 0, `page errors: ${JSON.stringify(r.pageErrors)}`);
  assert.equal(r.error, null);

  // Timings and memory sanity checks
  assert.ok(r.timingsMs.esmLoad > 0);
  assert.ok(r.timingsMs.instantiate >= 0);
  assert.ok(r.timingsMs.sqlTotal > 0);
  assert.ok(r.memory && r.memory.usedJSHeapSize > 0);

  // SQLite engine identity
  assert.equal(typeof r.sqlite.libversion, "string");
  assert.ok(r.sqlite.libversion.length > 0);
  assert.ok(r.sqlite.libversionNumber > 0);
  assert.equal(r.sqlite.initRc, 0);

  // Every required SQL assertion
  const a = r.assertions;
  assert.equal(a.openMemory.pass, true);
  assert.equal(a.createTable.pass, true);
  assert.equal(a.insertRows.pass, true);

  assert.equal(a.selectCount.pass, true);
  assert.equal(a.selectCount.value, 2);

  assert.equal(a.selectValueById.pass, true);
  assert.equal(a.selectValueById.value, "beta");

  assert.equal(a.transactionRollback.pass, true);
  assert.equal(a.transactionRollback.countInsideTx, 3);
  assert.equal(a.transactionRollback.countAfterRollback, 2);
  assert.equal(a.transactionRollback.id3CountAfterRollback, 0);

  assert.equal(a.preparedStatement.pass, true);
  assert.equal(a.preparedStatement.outId, 10);
  assert.equal(a.preparedStatement.insertStepRc, 101);
  assert.equal(a.preparedStatement.selectStepRc, 100);
  assert.equal(a.preparedStatement.selectDoneRc, 101);

  assert.equal(a.nullHandling.pass, true);
  assert.equal(a.nullHandling.columnType, 5);

  assert.equal(a.utf8RoundTrip.pass, true);
  assert.equal(a.utf8RoundTrip.value, EXPECTED_UTF8_SAMPLE);

  assert.equal(a.blobRoundTrip.pass, true);
  assert.equal(a.blobRoundTrip.byteLength, EXPECTED_BLOB_BYTES.length);
  assert.deepEqual(a.blobRoundTrip.bytes, EXPECTED_BLOB_BYTES);

  assert.equal(a.int64BigInt.pass, true);
  assert.equal(a.int64BigInt.valueType, "bigint");
  assert.equal(a.int64BigInt.value, EXPECTED_BIGINT_STR);

  assert.equal(a.syntaxErrorRecovery.pass, true);
  assert.notEqual(a.syntaxErrorRecovery.errorRc, 0);
  assert.ok(a.syntaxErrorRecovery.errmsg.length > 0);
  assert.equal(a.syntaxErrorRecovery.countAfterError, 2);

  assert.equal(a.closeAndReopen.pass, true);
  assert.equal(a.closeAndReopen.close1Rc, 0);
  assert.equal(a.closeAndReopen.reopenRc, 0);
  assert.equal(a.closeAndReopen.reopenValue, "fresh-ok");
  assert.equal(a.closeAndReopen.close2Rc, 0);
});
