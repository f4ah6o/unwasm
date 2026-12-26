import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  measureDirJsSizes,
  measureColdImport,
  median,
} from "./esm_startup_bench.mjs";

test("median computes odd and even medians accurately", () => {
  assert.equal(median([30, 10, 20]), 20);
  assert.equal(median([40, 10, 20, 30]), 25);
  assert.equal(median([]), null);
});

test("measureDirJsSizes counts raw, gzip, and _shared.mjs bytes", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "p26_esm_size_"));
  try {
    fs.writeFileSync(path.join(dir, "_shared.mjs"), "export function $oob(){throw new Error('oob');}\n");
    fs.writeFileSync(path.join(dir, "chunk_000.mjs"), "import{$oob}from'./_shared.mjs';export function register_chunk(rt){rt.ok=$oob;}\n");
    fs.writeFileSync(path.join(dir, "index.mjs"), "import{register_chunk}from'./chunk_000.mjs';export function registerAll(rt){register_chunk(rt);}\n");
    fs.writeFileSync(path.join(dir, "ignored.d.ts"), "export declare function registerAll(rt: any): void;\n");
    const sz = measureDirJsSizes(dir);
    assert.equal(sz.jsFiles, 3);
    assert.ok(sz.sharedBytes > 0);
    assert.ok(sz.rawBytes > sz.sharedBytes);
    assert.ok(sz.gzipBytes > 0);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test("measureColdImport loads hoisted split ESM cleanly in fresh Node process", () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "p26_esm_cold_"));
  try {
    fs.writeFileSync(path.join(dir, "_shared.mjs"), "export function add(a,b){return a+b;}\n");
    fs.writeFileSync(path.join(dir, "chunk_000.mjs"), "import{add}from'./_shared.mjs';export function register_chunk(rt){rt.val=add(2,40);}\n");
    fs.writeFileSync(path.join(dir, "index.mjs"), "import{register_chunk}from'./chunk_000.mjs';export function registerAll(rt){register_chunk(rt);return rt.val;}\n");
    const cold = measureColdImport(dir, { runs: 2 });
    assert.equal(cold.runs, 2);
    assert.ok(cold.importMsMedian >= 0);
    assert.ok(cold.exports.includes("registerAll"));
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
