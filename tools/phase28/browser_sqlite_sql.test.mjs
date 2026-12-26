// Phase 28/29 tests: Real Browser Pure-JS SQLite SQL Execution & Assertion Integrity
// Run with: node --test tools/phase28/browser_sqlite_sql.test.mjs

import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import test from "node:test";

import {
  EXPECTED_BIGINT_STR,
  EXPECTED_BIGINT_VALUES,
  EXPECTED_BLOB_BYTES,
  EXPECTED_UTF8_SAMPLE,
  REQUIRED_SQLITE_ASSERTION_IDS,
  buildSqliteSqlHarnessMjs,
  evaluateSqliteAssertionSuite,
  runBrowserSqliteSql,
  validateInt64BigIntResults,
} from "./browser_sqlite_sql.mjs";
import { auditJsSourceForBrowser, auditSplitDirForBrowser, detectBrowserEngines } from "../phase26/browser_compat.mjs";

const SPLIT_DIR = process.env.UNWASM_SQLITE3_SPLIT_DIR || "/tmp/unwasm_p28/tmp_f/sqlite3-split";

function makePassingAssertionMap() {
  const out = {};
  for (const id of REQUIRED_SQLITE_ASSERTION_IDS) {
    out[id] = { id, executed: true, ok: true, pass: true };
  }
  return out;
}

function makePassingInt64Cases() {
  return EXPECTED_BIGINT_VALUES.map((c) => ({
    label: c.label,
    id: c.id,
    valueType: "bigint",
    value: BigInt(c.str).toString(),
    expected: c.str,
    pass: true,
  }));
}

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
  assert.ok(src.includes("evaluateSqliteAssertionSuite"), "harness must use unified assertion validator");
  assert.ok(src.includes("validateInt64BigIntResults"), "harness must use unified BigInt validator");
  assert.ok(!src.includes("import.meta.dirname"), "must never use import.meta.dirname");

  // Ensure the harness itself doesn't contain forbidden Node-only APIs
  const audit = auditJsSourceForBrowser(src, "harness.mjs");
  const nonWasmFindings = audit.findings.filter((f) => f.id !== "webassembly_ref");
  assert.equal(nonWasmFindings.length, 0, `unexpected non-Wasm findings: ${JSON.stringify(nonWasmFindings)}`);
});

test("evaluateSqliteAssertionSuite passes only when all required IDs execute and pass", () => {
  const valid = makePassingAssertionMap();
  const resObj = evaluateSqliteAssertionSuite(valid);
  assert.equal(resObj.ok, true);
  assert.equal(resObj.passed, REQUIRED_SQLITE_ASSERTION_IDS.length);
  assert.deepEqual(resObj.missingIds, []);
  assert.deepEqual(resObj.duplicateIds, []);
  assert.deepEqual(resObj.unexpectedIds, []);
  assert.deepEqual(resObj.unexecutedIds, []);
  assert.deepEqual(resObj.failedIds, []);

  const validArr = REQUIRED_SQLITE_ASSERTION_IDS.map((id) => ({
    id,
    executed: true,
    ok: true,
    pass: true,
  }));
  const resArr = evaluateSqliteAssertionSuite(validArr);
  assert.equal(resArr.ok, true);
  assert.equal(resArr.passed, REQUIRED_SQLITE_ASSERTION_IDS.length);
});

test("NEGATIVE: evaluateSqliteAssertionSuite rejects empty object {}", () => {
  const res = evaluateSqliteAssertionSuite({});
  assert.equal(res.ok, false);
  assert.equal(res.reason, "empty_assertions");
  assert.deepEqual(res.missingIds, [...REQUIRED_SQLITE_ASSERTION_IDS]);
});

test("NEGATIVE: evaluateSqliteAssertionSuite rejects missing 1 required ID", () => {
  const partial = makePassingAssertionMap();
  delete partial.int64BigInt;
  const res = evaluateSqliteAssertionSuite(partial);
  assert.equal(res.ok, false);
  assert.equal(res.reason, "missing_required_assertions");
  assert.deepEqual(res.missingIds, ["int64BigInt"]);
});

test("NEGATIVE: evaluateSqliteAssertionSuite rejects duplicate assertion IDs", () => {
  const dupEntries = REQUIRED_SQLITE_ASSERTION_IDS.map((id) => ({
    id,
    executed: true,
    ok: true,
    pass: true,
  }));
  dupEntries.push({ id: "openMemory", executed: true, ok: true, pass: true });
  const res = evaluateSqliteAssertionSuite(dupEntries);
  assert.equal(res.ok, false);
  assert.equal(res.reason, "duplicate_assertion_ids");
  assert.deepEqual(res.duplicateIds, ["openMemory"]);
});

test("NEGATIVE: evaluateSqliteAssertionSuite rejects unexpected extra assertion ID", () => {
  const extra = makePassingAssertionMap();
  extra.bogusUnexpectedCheck = { id: "bogusUnexpectedCheck", executed: true, ok: true, pass: true };
  const res = evaluateSqliteAssertionSuite(extra);
  assert.equal(res.ok, false);
  assert.equal(res.reason, "unexpected_assertion_ids");
  assert.deepEqual(res.unexpectedIds, ["bogusUnexpectedCheck"]);
});

test("NEGATIVE: evaluateSqliteAssertionSuite rejects unexecuted assertion", () => {
  const unexec = makePassingAssertionMap();
  unexec.blobRoundTrip = { id: "blobRoundTrip", executed: false, ok: true, pass: true };
  const res = evaluateSqliteAssertionSuite(unexec);
  assert.equal(res.ok, false);
  assert.equal(res.reason, "unexecuted_assertions");
  assert.deepEqual(res.unexecutedIds, ["blobRoundTrip"]);
});

test("NEGATIVE: evaluateSqliteAssertionSuite rejects failed or conflicting ok/pass flags", () => {
  const failed = makePassingAssertionMap();
  failed.utf8RoundTrip = { id: "utf8RoundTrip", executed: true, ok: true, pass: false };
  const res = evaluateSqliteAssertionSuite(failed);
  assert.equal(res.ok, false);
  assert.equal(res.reason, "failed_assertions");
  assert.deepEqual(res.failedIds, ["utf8RoundTrip"]);
});

test("NEGATIVE: premature termination (incomplete run) fails validation", () => {
  // Simulates harness stopping after only the first 3 assertions
  const truncated = REQUIRED_SQLITE_ASSERTION_IDS.slice(0, 3).map((id) => ({
    id,
    executed: true,
    ok: true,
    pass: true,
  }));
  const res = evaluateSqliteAssertionSuite(truncated);
  assert.equal(res.ok, false);
  assert.equal(res.reason, "missing_required_assertions");
  assert.equal(res.missingIds.length, REQUIRED_SQLITE_ASSERTION_IDS.length - 3);
});

test("NEGATIVE: JS exception in harness yields ok=false and non-null error", () => {
  const src = buildSqliteSqlHarnessMjs({ transport: "cdp-file" });
  assert.ok(src.includes("catch (err) {\n    report.ok = false;"));
  assert.ok(src.includes("report.error = err && err.stack ? err.stack : String(err);"));
  const exceptionReport = {
    ok: false,
    error: "TypeError: simulated runtime failure",
    assertions: {},
    assertionSummary: evaluateSqliteAssertionSuite({}),
  };
  assert.equal(exceptionReport.ok, false);
  assert.equal(exceptionReport.assertionSummary.ok, false);
  assert.ok(exceptionReport.error.includes("simulated runtime failure"));
});

test("NEGATIVE: missing browser returns ok=false, skipped=true, and failing assertionSummary", async (t) => {
  if (!existsSync(SPLIT_DIR)) {
    t.skip(`split dir not found: ${SPLIT_DIR}`);
    return;
  }
  const res = await runBrowserSqliteSql({
    splitDir: SPLIT_DIR,
    detectEnginesFn: () => ({ chromium: { installed: false, execPath: null } }),
  });
  assert.equal(res.ok, false);
  assert.equal(res.skipped, true);
  assert.equal(res.browserReport, null);
  assert.equal(res.assertionSummary.ok, false);
});

test("NEGATIVE: Number-converted BigInt roundtrip fails true 64-bit precision validation", () => {
  const validCases = makePassingInt64Cases();
  assert.equal(validateInt64BigIntResults(validCases).ok, true);

  // Confirm EXPECTED_BIGINT_STR (9007199254740993) loses precision if passed through Number
  const lossyBig = BigInt(Number("9007199254740993"));
  assert.equal(lossyBig.toString(), "9007199254740992");
  assert.notEqual(lossyBig, BigInt("9007199254740993"));

  const corrupted = validCases.map((c) =>
    c.label === "max_safe_plus_1" ? { ...c, value: lossyBig.toString() } : c,
  );
  const res = validateInt64BigIntResults(corrupted);
  assert.equal(res.ok, false);
  assert.equal(res.reason, "int64_precision_mismatch");
  assert.deepEqual(res.failedLabels, ["max_safe_plus_1"]);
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
  assert.equal(res.assertionSummary.ok, true);
  assert.equal(res.assertionSummary.passed, REQUIRED_SQLITE_ASSERTION_IDS.length);
  assert.equal(res.int64Validation.ok, true);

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
  assert.equal(a.int64BigInt.cases.length, 4);
  for (const exp of EXPECTED_BIGINT_VALUES) {
    const found = a.int64BigInt.cases.find((c) => c.label === exp.label);
    assert.ok(found, `missing int64 case ${exp.label}`);
    assert.equal(found.pass, true, `int64 case ${exp.label} failed: ${JSON.stringify(found)}`);
    assert.equal(found.valueType, "bigint");
    assert.equal(found.value, exp.str);
  }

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
