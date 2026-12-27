// Phase 28/29 tests: Real Browser Pure-JS SQLite SQL Execution & Assertion Integrity
// Run with: node --test tools/phase28/browser_sqlite_sql.test.mjs

import assert from "node:assert/strict";
import crypto from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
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
  validateSqliteSplitArtifact,
} from "./browser_sqlite_sql.mjs";
import { auditJsSourceForBrowser, auditSplitDirForBrowser, detectBrowserEngines } from "../phase26/browser_compat.mjs";
import { recordCompletedStageManifest } from "../phase26/artifact_validation.mjs";

const SPLIT_DIR = process.env.UNWASM_SQLITE3_SPLIT_DIR || "";
const REQUIRE_QUALIFICATION = process.env.UNWASM_REQUIRE_QUALIFICATION === "1";

function requireOrSkipSplitDir(t) {
  if (SPLIT_DIR && existsSync(SPLIT_DIR)) return true;
  if (REQUIRE_QUALIFICATION) {
    assert.fail(
      `UNWASM_REQUIRE_QUALIFICATION=1 requires a valid UNWASM_SQLITE3_SPLIT_DIR (got: ${SPLIT_DIR || "<unset>"})`,
    );
  }
  t.skip(`dev mode: UNWASM_SQLITE3_SPLIT_DIR not set or missing (${SPLIT_DIR || "<unset>"})`);
  return false;
}

const TEST_WASM_SHA256 = "179b9ead9276152427a51ff88a9e670fb35a13ff432713f9fdf0a4788ecdb3b5";
const TEST_UPSTREAM_SHA256 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const TEST_BIN_SHA256 = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

function makeTempSplitFixture(wasmSha256 = TEST_WASM_SHA256, { writeManifest = true } = {}) {
  const workDir = mkdtempSync(path.join(os.tmpdir(), "unwasm-r030-sqlite-"));
  const splitDir = path.join(workDir, "sqlite3-split");
  mkdirSync(splitDir, { recursive: true });
  const chunkSrc = "export function f_0() { return 42; }\n";
  const indexSrc = "import { f_0 } from './chunk_0.mjs';\nexport function registerAll() { return f_0(); }\n";
  const metaSrc = JSON.stringify({ module: "sqlite3", memInitial: 16 }) + "\n";
  writeFileSync(path.join(splitDir, "chunk_0.mjs"), chunkSrc, "utf8");
  writeFileSync(path.join(splitDir, "index.mjs"), indexSrc, "utf8");
  writeFileSync(path.join(splitDir, "w2m_meta.json"), metaSrc, "utf8");
  let manifestPath = null;
  if (writeManifest) {
    const rec = recordCompletedStageManifest({
      workDir,
      stage: "split-esm",
      stageDir: splitDir,
      identity: {
        source: {
          git_commit: "f9bc2f3d316b51c612d790ca9f70c868905f3e6a",
          dirty: false,
          dirty_fingerprint_sha256: null,
          reusable: true,
        },
        input: {
          fixture_name: "sqlite3",
          fixture_version: "3.49.1",
          wasm_sha256: wasmSha256,
          wasm_bytes: 1024,
        },
        compiler: {
          binary_path: "/usr/local/bin/unwasm",
          binary_sha256: TEST_BIN_SHA256,
          moon_version: "moon 0.1.20261218",
          moonc_version: "moonc 0.1.20261218",
          target: "js",
          build_profile: "release",
        },
        config: {
          ssa_simplify: "all",
          demand_i64: false,
          minify: false,
          bundle: false,
          lazy: false,
          build_flags: [],
          split_flags: [],
        },
        dependencies: {
          upstream_manifest_sha256: TEST_UPSTREAM_SHA256,
        },
      },
      durationMs: 12.5,
    });
    manifestPath = rec.path;
  }
  return { workDir, splitDir, manifestPath };
}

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

test("NEGATIVE: missing browser returns SKIP in dev mode and FAIL in qualification mode", async () => {
  const { workDir, splitDir } = makeTempSplitFixture();
  try {
    const devRes = await runBrowserSqliteSql({
      splitDir,
      requireQualification: false,
      detectEnginesFn: () => ({ chromium: { installed: false, execPath: null } }),
    });
    assert.equal(devRes.ok, false);
    assert.equal(devRes.skipped, true);
    assert.equal(devRes.status, "SKIP");
    assert.equal(devRes.browserReport, null);
    assert.equal(devRes.assertionSummary.ok, false);

    // Qualification mode requires BOTH manifest and expectedWasmSha256
    const missingHashQual = await runBrowserSqliteSql({
      splitDir,
      requireQualification: true,
      expectedWasmSha256: null,
      detectEnginesFn: () => ({ chromium: { installed: false, execPath: null } }),
    });
    assert.equal(missingHashQual.ok, false);
    assert.equal(missingHashQual.skipped, false);
    assert.equal(missingHashQual.status, "FAIL");
    assert.equal(missingHashQual.reason, "qualification_requires_expected_wasm_sha256");

    const qualRes = await runBrowserSqliteSql({
      splitDir,
      requireQualification: true,
      expectedWasmSha256: TEST_WASM_SHA256,
      detectEnginesFn: () => ({ chromium: { installed: false, execPath: null } }),
    });
    assert.equal(qualRes.ok, false);
    assert.equal(qualRes.skipped, false);
    assert.equal(qualRes.status, "FAIL");
    assert.equal(qualRes.reason, "qualification_requires_chromium");
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});

test("NEGATIVE: qualification mode fails closed when manifest is missing", async () => {
  const { workDir, splitDir } = makeTempSplitFixture(TEST_WASM_SHA256, { writeManifest: false });
  try {
    const res = await runBrowserSqliteSql({
      splitDir,
      requireQualification: true,
      expectedWasmSha256: TEST_WASM_SHA256,
      detectEnginesFn: () => ({ chromium: { installed: false, execPath: null } }),
    });
    assert.equal(res.ok, false);
    assert.equal(res.skipped, false);
    assert.equal(res.status, "FAIL");
    assert.equal(res.reason, "missing_artifact_manifest");
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
});

test("validateSqliteSplitArtifact enforces canonical phase22 manifest and rejects stale, tampered, empty, or unlisted artifacts", () => {
  const missing = validateSqliteSplitArtifact("/nonexistent/unwasm-r030-split");
  assert.equal(missing.ok, false);
  assert.equal(missing.reason, "split_dir_missing");

  const { workDir, splitDir, manifestPath } = makeTempSplitFixture();
  try {
    const valid = validateSqliteSplitArtifact(splitDir, {
      expectedWasmSha256: TEST_WASM_SHA256,
      requireManifest: true,
    });
    assert.equal(valid.ok, true);
    assert.equal(valid.verifiedFiles, 3);
    assert.match(valid.treeSha256, /^[0-9a-f]{64}$/);

    const stale = validateSqliteSplitArtifact(splitDir, {
      expectedWasmSha256: "0000000000000000000000000000000000000000000000000000000000000000",
      requireManifest: true,
    });
    assert.equal(stale.ok, false);
    assert.match(stale.reason, /wasm_sha256_mismatch/);

    // Reject unlisted extra chunk (tree_sha256 + file_count mismatch)
    const extraChunk = path.join(splitDir, "chunk_extra.mjs");
    writeFileSync(extraChunk, "export function f_extra() { return 99; }\n", "utf8");
    const withUnlisted = validateSqliteSplitArtifact(splitDir, {
      expectedWasmSha256: TEST_WASM_SHA256,
      requireManifest: true,
    });
    assert.equal(withUnlisted.ok, false);
    assert.match(withUnlisted.reason, /artifact_tree_hash_mismatch/);
    rmSync(extraChunk);

    // 1-byte flip with identical file size
    const origChunk = readFileSync(path.join(splitDir, "chunk_0.mjs"), "utf8");
    writeFileSync(path.join(splitDir, "chunk_0.mjs"), "export function f_0() { return 43; }\n", "utf8");
    const tampered = validateSqliteSplitArtifact(splitDir, { requireManifest: true });
    assert.equal(tampered.ok, false);
    assert.match(tampered.reason, /artifact_tree_hash_mismatch/);
    writeFileSync(path.join(splitDir, "chunk_0.mjs"), origChunk, "utf8");

    // Reject missing referenced chunk from index.mjs
    rmSync(path.join(splitDir, "chunk_0.mjs"));
    const missingChunk = validateSqliteSplitArtifact(splitDir, { requireManifest: true });
    assert.equal(missingChunk.ok, false);
    assert.match(missingChunk.reason, /missing_referenced_chunk:chunk_0\.mjs/);
    writeFileSync(path.join(splitDir, "chunk_0.mjs"), origChunk, "utf8");

    // Reject non-canonical status="completed" or empty artifacts.files
    const origManifestRaw = readFileSync(manifestPath, "utf8");
    const badStatus = JSON.parse(origManifestRaw);
    badStatus.status = "completed";
    writeFileSync(manifestPath, JSON.stringify(badStatus), "utf8");
    const rejectedStatus = validateSqliteSplitArtifact(splitDir, { requireManifest: true });
    assert.equal(rejectedStatus.ok, false);
    assert.match(rejectedStatus.reason, /incomplete stage build: status=completed/);

    const emptyFiles = JSON.parse(origManifestRaw);
    emptyFiles.artifacts.file_count = 0;
    emptyFiles.artifacts.files = [];
    writeFileSync(manifestPath, JSON.stringify(emptyFiles), "utf8");
    const rejectedEmpty = validateSqliteSplitArtifact(splitDir, { requireManifest: true });
    assert.equal(rejectedEmpty.ok, false);
    assert.equal(rejectedEmpty.reason, "empty_artifact_manifest_files");
  } finally {
    rmSync(workDir, { recursive: true, force: true });
  }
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
  if (!requireOrSkipSplitDir(t)) return;
  const audit = auditSplitDirForBrowser(SPLIT_DIR);
  assert.equal(audit.ok, true, `static audit failed: ${JSON.stringify(audit.findings)}`);
  assert.ok(audit.filesScanned >= 12);
  assert.equal(audit.findings.length, 0);
});

test("headless Chromium executes full real SQLite SQL workload with WebAssembly undefined", async (t) => {
  if (!requireOrSkipSplitDir(t)) return;
  const engines = detectBrowserEngines();
  if (!engines.chromium.installed) {
    if (REQUIRE_QUALIFICATION) {
      assert.fail("UNWASM_REQUIRE_QUALIFICATION=1 requires Chromium to be installed");
    }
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
