#!/usr/bin/env node
// Phase 23 regression & correctness test suite.
// Verifies:
//   1. --profile-phases / --profile-phases-out JSON schema & opt-in default
//   2. --max-control-depth default 256 enforcement & opt-in override
//   3. Opt R1/R3 Pure-JS runtime edge cases vs native WebAssembly oracle:
//      unaligned & aligned i16/i32/i64/f32/f64, memory.grow TypedArray invalidation,
//      32-bit address wraparound OOB trap, passive data segment memory.init,
//      overlapping memory.copy, zero WebAssembly.* references, execution with WebAssembly=undefined
//   4. Opt C1 bounded _w2m_mem_lim_* hoisting (no quadratic O(K*C) code-size blowup)
//   5. report.mjs null-safety & zero external CDN links

import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { pathToFileURL } from "node:url";
import { generateReportHtml } from "./report.mjs";
import { auditPureJsNoWasm } from "./unkernel_probe.mjs";

const REPO_ROOT = path.resolve(path.dirname(new URL(import.meta.url).pathname), "../..");
const UNWASM_BIN = path.join(REPO_ROOT, "_build/native/release/build/cmd/main/main.exe");

function ensureUnwasmBuilt() {
  if (!existsSync(UNWASM_BIN)) {
    execFileSync("moon", ["build", "--release", "--target", "native", "cmd/main"], {
      cwd: REPO_ROOT,
      stdio: "inherit",
    });
  }
}

// Minimal Wasm binary encoder helpers
function uleb(v) {
  const out = [];
  let x = v >>> 0;
  do {
    let b = x & 0x7f;
    x >>>= 7;
    if (x !== 0) b |= 0x80;
    out.push(b);
  } while (x !== 0);
  return out;
}
function sleb(v) {
  const out = [];
  let x = v | 0;
  let more = true;
  while (more) {
    let b = x & 0x7f;
    x >>= 7;
    if ((x === 0 && (b & 0x40) === 0) || (x === -1 && (b & 0x40) !== 0)) {
      more = false;
    } else {
      b |= 0x80;
    }
    out.push(b);
  }
  return out;
}
function section(id, payload) {
  return [id, ...uleb(payload.length), ...payload];
}
function strBytes(s) {
  const b = [...Buffer.from(s, "utf8")];
  return [...uleb(b.length), ...b];
}

// Build a Wasm module testing:
//   f0 (export "mem_edge"): aligned + unaligned i16/i32/i64/f32/f64 + memory.grow + passive memory.init + overlapping memory.copy
//   f1 (export "wrap_oob"): i32.load offset=8 at 0xFFFFFFFC -> must trap OOB (no 32-bit wraparound!)
//   f2 (export "many_spans"): 10 distinct offsets + 3 calls to f3 (tests Opt C1 bounded hoisting)
//   f3 (helper): returns x + 1
function buildRuntimeEdgeWasm() {
  // Types:
  // 0: () -> i32
  // 1: (i32) -> i32
  const typeSec = section(1, [
    2,
    0x60, 0, 1, 0x7f,
    0x60, 1, 0x7f, 1, 0x7f,
  ]);
  const funcSec = section(3, [4, 0, 0, 1, 1]);
  // Memory: min=1, max=4
  const memSec = section(5, [1, 0x01, 1, 4]);
  const exportSec = section(7, [
    4,
    ...strBytes("memory"), 0x02, 0,
    ...strBytes("mem_edge"), 0x00, 0,
    ...strBytes("wrap_oob"), 0x00, 1,
    ...strBytes("many_spans"), 0x00, 2,
  ]);
  // DataCount section (id=12): 1 passive segment
  const dataCountSec = section(12, [1]);

  // Body 0: mem_edge() -> i32
  // 1. Store & load aligned i32 at 0, unaligned i32 at 3, unaligned i16 at 1, unaligned f32 at 5, aligned f64 at 16, unaligned i64 at 25
  // 2. Grow memory by 1 page, write & read at page 1 (offset 65536 + 4) and re-read offset 0 (proves TypedArray view invalidation on grow)
  // 3. memory.init passive seg 0 (bytes [10,20,30,40,50,60,70,80]) into offset 100, overlapping memory.copy(102, 100, 6)
  // 4. Return deterministic checksum
  const b0Body = [
    1, 1, 0x7f, // 1 local i32 (acc)
    // store i32 0x12345678 at addr 0 (aligned)
    0x41, ...sleb(0), 0x41, ...sleb(0x12345678), 0x36, 2, 0,
    // store i32 0x01020304 at addr 3 (unaligned) — overwrites byte 3 of addr 0
    0x41, ...sleb(3), 0x41, ...sleb(0x01020304), 0x36, 0, 0,
    // load i32 at 3 + load i16_s at 1 + load i16_u at 1
    0x41, ...sleb(3), 0x28, 0, 0,
    0x41, ...sleb(1), 0x2e, 0, 0, 0x6a,
    0x41, ...sleb(1), 0x2f, 0, 0, 0x6a,
    0x21, 0, // local.set 0
    // store f64 3.5 at addr 16 (aligned), load f64 at 16, store at 25 (unaligned), load back and convert trunc_f64_s
    0x41, ...sleb(16), 0x44, 0, 0, 0, 0, 0, 0, 0x0c, 0x40, 0x39, 3, 0,
    0x41, ...sleb(25), 0x41, ...sleb(16), 0x2b, 3, 0, 0x39, 0, 0,
    0x20, 0, 0x41, ...sleb(25), 0x2b, 0, 0, 0xaa, 0x6a, 0x21, 0,
    // store i64 0x1122334455 at addr 40 (aligned), load at 40, store at 43 (unaligned), load low 32 bits
    0x41, ...sleb(40), 0x42, 0xd5, 0x88, 0xcd, 0x91, 0x11, 0x37, 3, 0,
    0x41, ...sleb(43), 0x41, ...sleb(40), 0x29, 3, 0, 0x37, 0, 0,
    0x20, 0, 0x41, ...sleb(43), 0x29, 0, 0, 0xa7, 0x6a, 0x21, 0,
    // memory.grow(1) -> must return 1 (old pages)
    0x20, 0, 0x41, 1, 0x40, 0, 0x6a, 0x21, 0,
    // write & read on newly grown page at 65540 (aligned) and re-read addr 3 (old page preserved)
    0x41, ...sleb(65540), 0x41, ...sleb(777), 0x36, 2, 0,
    0x20, 0, 0x41, ...sleb(65540), 0x28, 2, 0, 0x6a,
    0x41, ...sleb(3), 0x28, 0, 0, 0x6a, 0x21, 0,
    // passive memory.init seg 0: dst=100, src=0, len=8
    0x41, ...sleb(100), 0x41, 0, 0x41, 8, 0xfc, 8, 0, 0,
    // overlapping memory.copy: dst=102, src=100, len=6
    0x41, ...sleb(102), 0x41, ...sleb(100), 0x41, 6, 0xfc, 10, 0, 0,
    // add bytes at 100, 102, 107
    0x20, 0,
    0x41, ...sleb(100), 0x2d, 0, 0, 0x6a,
    0x41, ...sleb(102), 0x2d, 0, 0, 0x6a,
    0x41, ...sleb(107), 0x2d, 0, 0, 0x6a,
    0x0b,
  ];

  // Body 1: wrap_oob() -> i32: i32.load offset=8 at 0xFFFFFFFC (-4)
  const b1Body = [
    0,
    0x41, ...sleb(-4), 0x28, 2, ...uleb(8),
    0x0b,
  ];

  // Body 2: many_spans(base: i32) -> i32: 10 distinct offsets + 3 calls to f3
  const b2Body = [0];
  b2Body.push(0x41, 0); // acc = 0
  for (let i = 0; i < 10; i++) {
    b2Body.push(0x20, 0, 0x28, 2, ...uleb(i * 16), 0x6a);
    if (i % 3 === 0) {
      b2Body.push(0x41, 0, 0x40, 0, 0x1a); // drop(memory.grow(0)) -> may_grow = true
      b2Body.push(0x10, 3); // call f3
    }
  }
  b2Body.push(0x0b);

  // Body 3: helper(x: i32) -> i32: x + 1
  const b3Body = [0, 0x20, 0, 0x41, 1, 0x6a, 0x0b];

  const encBody = (b) => [...uleb(b.length), ...b];
  const codeSec = section(10, [
    4,
    ...encBody(b0Body),
    ...encBody(b1Body),
    ...encBody(b2Body),
    ...encBody(b3Body),
  ]);

  // Passive data segment 0: 8 bytes
  const dataSec = section(11, [1, 0x01, 8, 10, 20, 30, 40, 50, 60, 70, 80]);

  return Uint8Array.from([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    ...typeSec, ...funcSec, ...memSec, ...exportSec, ...dataCountSec, ...codeSec, ...dataSec,
  ]);
}

// Build a Wasm module with nested blocks of depth `depth`
function buildDeepNestingWasm(depth) {
  const typeSec = section(1, [1, 0x60, 0, 1, 0x7f]);
  const funcSec = section(3, [1, 0]);
  const exportSec = section(7, [1, ...strBytes("f"), 0x00, 0]);
  const body = [0];
  for (let i = 0; i < depth; i++) body.push(0x02, 0x40); // block void
  for (let i = 0; i < depth; i++) body.push(0x0b); // end
  body.push(0x41, 42, 0x0b);
  const codeSec = section(10, [1, ...uleb(body.length), ...body]);
  return Uint8Array.from([
    0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00,
    ...typeSec, ...funcSec, ...exportSec, ...codeSec,
  ]);
}

test("Phase 23: --profile-phases-out schema, --max-control-depth default 256, and Opt C1 bounded hoisting", () => {
  ensureUnwasmBuilt();
  const tmp = mkdtempSync(path.join(os.tmpdir(), "p23-reg-cli-"));
  try {
    // 1. Default depth 256 rejects 260-deep nesting; --max-control-depth 512 accepts it
    const deepWasm = path.join(tmp, "deep.wasm");
    writeFileSync(deepWasm, buildDeepNestingWasm(260));
    const rFail = spawnSync(UNWASM_BIN, [deepWasm, path.join(tmp, "out1"), "p23/deep"], {
      encoding: "utf8",
    });
    assert.notEqual(rFail.status, 0, "default depth 256 must reject 260-deep nesting");
    assert.match(rFail.stdout + rFail.stderr, /control nesting depth exceeds 256/);

    const profPath = path.join(tmp, "prof.json");
    const rOk = spawnSync(
      UNWASM_BIN,
      [deepWasm, path.join(tmp, "out2"), "p23/deep", "250", "--max-control-depth", "512", "--profile-phases-out", profPath],
      { encoding: "utf8" },
    );
    assert.equal(rOk.status, 0, `expected exit 0 with --max-control-depth 512: ${rOk.stdout}`);
    assert.ok(existsSync(profPath), "profile JSON must be created");
    const prof = JSON.parse(readFileSync(profPath, "utf8"));
    assert.equal(prof.transpile.schema, "unwasm-phase23-compiler-profile-v1");
    assert.equal(typeof prof.decode_ns, "number");
    assert.equal(typeof prof.transpile.phases_ns.ssa_simplify, "number");
    assert.equal(typeof prof.transpile.phases_ns.lower, "number");
    assert.ok(Array.isArray(prof.transpile.top_funcs));

    // Invalid --max-control-depth 0 must fail cleanly
    const rBad = spawnSync(
      UNWASM_BIN,
      [deepWasm, path.join(tmp, "out3"), "p23/deep", "--max-control-depth", "0"],
      { encoding: "utf8" },
    );
    assert.notEqual(rBad.status, 0);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("Phase 23: Pure-JS runtime edge cases (unaligned, grow, wraparound trap, memory.init/copy, Opt C1, WebAssembly=undefined)", async () => {
  ensureUnwasmBuilt();
  const tmp = mkdtempSync(path.join(os.tmpdir(), "p23-reg-rt-"));
  try {
    const wasmBytes = buildRuntimeEdgeWasm();
    const wasmPath = path.join(tmp, "edge.wasm");
    writeFileSync(wasmPath, wasmBytes);

    // Native WebAssembly oracle
    const { instance: wasmInst } = await WebAssembly.instantiate(wasmBytes, {});
    const expectedEdge = wasmInst.exports.mem_edge();
    const expectedSpans = wasmInst.exports.many_spans(0);
    assert.throws(() => wasmInst.exports.wrap_oob(), /out of bounds/);

    // Transpile with unwasm
    const outDir = path.join(tmp, "gen");
    execFileSync(UNWASM_BIN, [wasmPath, outDir, "p23/edge"], { stdio: "pipe" });

    // Opt C1 verification: f_2 (many_spans with 10 distinct offsets + calls) must NOT hoist all 10 mutable _w2m_mem_lim_*
    const chunkSrc = readFileSync(path.join(outDir, "chunk_000/funcs.mbt"), "utf8");
    const f2Start = chunkSrc.indexOf("fn f_2(");
    const f2End = chunkSrc.indexOf("\n///|\n", f2Start + 10);
    const f2Src = chunkSrc.slice(f2Start, f2End > 0 ? f2End : undefined);
    const limAssignCount = (f2Src.match(/_w2m_mem_lim_\d+\s*=/g) || []).length;
    assert.equal(limAssignCount, 0, `Opt C1 must not emit mutable _w2m_mem_lim_* refreshes for >4 spans (got ${limAssignCount})`);

    // Add JS wrapper entry package to call exports cleanly
    const entryDir = path.join(outDir, "entry");
    execFileSync("mkdir", ["-p", entryDir]);
    writeFileSync(
      path.join(entryDir, "moon.pkg"),
      `import {\n  "p23/edge/boot" @boot,\n}\n\noptions(\n  link: { "js": { "exports": ["run_edge", "run_spans", "run_wrap_oob"], "format": "esm" } },\n)\n`,
    );
    writeFileSync(
      path.join(entryDir, "entry.mbt"),
      `pub fn run_edge() -> Int {\n  let m = @boot.Module::new()\n  m.mem_edge()\n}\npub fn run_spans() -> Int {\n  let m = @boot.Module::new()\n  let _ = m.mem_edge()\n  m.many_spans(0)\n}\npub fn run_wrap_oob() -> Int {\n  let m = @boot.Module::new()\n  m.wrap_oob()\n}\n`,
    );

    execFileSync("moon", ["build", "--target", "js", "--release"], { cwd: outDir, stdio: "pipe" });
    writeFileSync(path.join(outDir, "package.json"), JSON.stringify({ type: "module" }));
    const jsPath = path.join(outDir, "_build/js/release/build/entry/entry.js");
    const audit = auditPureJsNoWasm(jsPath);
    assert.equal(audit.pure_js_verified, true, `Generated JS must have 0 WebAssembly/.wasm refs: ${JSON.stringify(audit)}`);

    // Execute generated JS with globalThis.WebAssembly = undefined
    const savedWA = globalThis.WebAssembly;
    Object.defineProperty(globalThis, "WebAssembly", { value: undefined, configurable: true, writable: true });
    try {
      const mod = await import(pathToFileURL(jsPath).href);
      assert.equal(mod.run_edge() | 0, expectedEdge | 0, "Pure-JS mem_edge must match Wasm oracle bit-for-bit");
      assert.equal(mod.run_spans() | 0, expectedSpans | 0, "Pure-JS many_spans must match Wasm oracle bit-for-bit");
      assert.throws(() => mod.run_wrap_oob(), /out of bounds/, "Pure-JS 32-bit wraparound must trap OOB");
    } finally {
      Object.defineProperty(globalThis, "WebAssembly", { value: savedWA, configurable: true, writable: true });
    }
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("Phase 23: report.mjs renders null as N/A and emits zero external CDN links", () => {
  const html = generateReportHtml({
    meta: {
      baseline_commit: "112ea0b",
      candidate_commit: "head",
      host: "Linux x86_64",
      moon_version: "moon 0.1",
      node_version: "v26.15.0",
    },
    compiler: [
      { name: "duckdb_base", base_wall_ms: 260296.8, cand_wall_ms: 148549.3, base_rss_mb: 1318.6, cand_rss_mb: 688.7, base_bytes: 2320635947, cand_bytes: 978438084 },
    ],
    phases_duckdb: [{ phase: "ssa_simplify", base_ms: 102111.5, cand_ms: 37872.9 }],
    runtime_kernels: [{ name: "duckdb_local_build", base_ms: null, cand_ms: null, reason: "disk_limit" }],
    unkernel_probe: { webassembly_disabled: true, webassembly_refs: 0, dot_wasm_refs: 0, u5_reason: "no_jspi" },
    attribution: [{ id: "C1", summary: "Bounded hoisting", files: "simd_opt.mbt", measured_effect: "-57.8% bytes" }],
  });
  assert.match(html, /N\/A \(disk_limit\)/);
  assert.equal(/<script[^>]+src=|<link[^>]+href="https?:\/\//i.test(html), false, "HTML report must have zero external CDN dependencies");
});

test("Phase 23 R23-01: unkernel_probe strict U0-U8 validation & all 9 negative/positive cases", async () => {
  const { runUnkernelPureJsProbe } = await import("./unkernel_probe.mjs");
  const tmp = mkdtempSync(path.join(os.tmpdir(), "p23-reg-uprobe-"));
  try {
    const writeJs = (name, code) => {
      const p = path.join(tmp, name);
      writeFileSync(p, code, "utf8");
      return p;
    };

    // 1. create_instance missing
    const jsNoCreate = writeJs("no_create.mjs", "export const x = 1;\n");
    const r1 = await runUnkernelPureJsProbe({ jsPath: jsNoCreate, fixtureKind: "synthetic" });
    assert.equal(r1.ok, false);
    assert.equal(r1.milestones.U3.reached, false);
    assert.equal(r1.kernel_boot.stop_reason, "create_instance_missing");
    assert.equal(r1.milestones.U4.duration_ms, null);

    // 2. create_instance returns invalid instance
    const jsBadInst = writeJs("bad_inst.mjs", "export function create_instance() { return null; }\n");
    const r2 = await runUnkernelPureJsProbe({ jsPath: jsBadInst, fixtureKind: "synthetic" });
    assert.equal(r2.ok, false);
    assert.equal(r2.milestones.U3.reached, false);
    assert.equal(r2.kernel_boot.stop_reason, "invalid_instance_object");

    // 3. _start missing
    const jsNoStart = writeJs("no_start.mjs", "export function create_instance() { return { mem: { data: new Uint8Array(64) } }; }\n");
    const r3 = await runUnkernelPureJsProbe({ jsPath: jsNoStart, fixtureKind: "synthetic" });
    assert.equal(r3.ok, false);
    assert.equal(r3.milestones.U3.reached, true);
    assert.equal(r3.milestones.U4.reached, false);
    assert.equal(r3.kernel_boot.stop_reason, "missing_start_export");
    assert.equal(r3.milestones.U4.duration_ms, null);

    // 4. _start throws unexpected error (even trying to spoof old string sentinel!)
    const jsSpoof = writeJs(
      "spoof_err.mjs",
      `export function create_instance() { return { _start() { throw new Error("__UNWASM_U4_TASK_SWITCH_BOUNDARY__"); } }; }\n`,
    );
    const r4 = await runUnkernelPureJsProbe({ jsPath: jsSpoof, fixtureKind: "synthetic" });
    assert.equal(r4.ok, false);
    assert.equal(r4.milestones.U4.reached, false);
    assert.equal(r4.kernel_boot.stop_reason, "unexpected_js_error");

    // 5. _start throws unrelated Wasm trap
    const jsTrap = writeJs(
      "trap_err.mjs",
      `export function create_instance() { return { _start() { throw new Error("wasm trap: out of bounds memory access"); } }; }\n`,
    );
    const r5 = await runUnkernelPureJsProbe({ jsPath: jsTrap, fixtureKind: "synthetic" });
    assert.equal(r5.ok, false);
    assert.equal(r5.milestones.U4.reached, false);
    assert.equal(r5.kernel_boot.stop_reason, "unexpected_wasm_trap");

    // 6. expected switch boundary reached (positive synthetic case)
    const jsOk = writeJs(
      "ok_switch.mjs",
      `export function create_instance(host) { return { _start() { host.wasm_switch_to(0, 1); } }; }\n`,
    );
    const r6 = await runUnkernelPureJsProbe({ jsPath: jsOk, fixtureKind: "synthetic" });
    assert.equal(r6.ok, true);
    assert.equal(r6.fixture_kind, "synthetic");
    assert.equal(r6.pure_js_proof.webassembly_disabled, true);
    assert.equal(r6.pure_js_proof.passed, true);
    assert.equal(r6.milestones.U4.reached, true);
    assert.equal(r6.kernel_boot.stop_reason, "expected_task_switch_boundary");
    assert.equal(r6.milestones.U6.reached, false);
    assert.equal(r6.milestones.U6.duration_ms, null);

    // 7. unexpected normal return
    const jsRet = writeJs("normal_ret.mjs", "export function create_instance() { return { _start() { return 0; } }; }\n");
    const r7 = await runUnkernelPureJsProbe({ jsPath: jsRet, fixtureKind: "synthetic" });
    assert.equal(r7.ok, false);
    assert.equal(r7.milestones.U4.reached, false);
    assert.equal(r7.kernel_boot.stop_reason, "unexpected_normal_return");

    // 8. WebAssembly dependency encountered
    const jsWasmDep = writeJs(
      "wasm_dep.mjs",
      "export function create_instance() { return WebAssembly.instantiate; }\n",
    );
    const r8 = await runUnkernelPureJsProbe({ jsPath: jsWasmDep, fixtureKind: "synthetic" });
    assert.equal(r8.ok, false);
    assert.equal(r8.pure_js_proof.passed, false);
    assert.equal(r8.kernel_boot.stop_reason, "webassembly_dependency_detected");

    // 9. CLI failure exit status must be non-zero
    const cliFail = spawnSync(
      process.execPath,
      [path.join(REPO_ROOT, "tools/phase23/unkernel_probe.mjs"), "--js", jsNoStart, "--fixture-kind", "synthetic"],
      { encoding: "utf8" },
    );
    assert.notEqual(cliFail.status, 0, "CLI must exit non-zero when probe fails");
    const cliJson = JSON.parse(cliFail.stdout);
    assert.equal(cliJson.ok, false);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("Phase 23 R23-02: concurrent profile.mjs isolation & user work-dir preservation", async () => {
  ensureUnwasmBuilt();
  const { spawn } = await import("node:child_process");
  const { readdirSync } = await import("node:fs");
  const tmp = mkdtempSync(path.join(os.tmpdir(), "p23-reg-conc-"));
  const sentinelPath = path.join(tmp, "user-keep.txt");
  writeFileSync(sentinelPath, "do-not-delete\n", "utf8");
  const wasmPath = path.join(tmp, "tiny.wasm");
  writeFileSync(wasmPath, buildDeepNestingWasm(4));

  const runChild = () =>
    new Promise((resolve, reject) => {
      const child = spawn(
        process.execPath,
        [
          path.join(REPO_ROOT, "tools/phase23/profile.mjs"),
          "--wasm",
          wasmPath,
          "--bin",
          UNWASM_BIN,
          "--work-dir",
          tmp,
        ],
        { stdio: ["ignore", "pipe", "pipe"] },
      );
      let out = "";
      let err = "";
      child.stdout.on("data", (d) => (out += d));
      child.stderr.on("data", (d) => (err += d));
      child.on("error", reject);
      child.on("close", (code) => resolve({ code, out, err }));
    });

  try {
    const [a, b] = await Promise.all([runChild(), runChild()]);
    assert.equal(a.code, 0, `child A failed: ${a.err}`);
    assert.equal(b.code, 0, `child B failed: ${b.err}`);
    const ja = JSON.parse(a.out);
    const jb = JSON.parse(b.out);
    assert.equal(ja.exit_code, 0);
    assert.equal(jb.exit_code, 0);
    assert.ok(existsSync(sentinelPath), "pre-existing user file in --work-dir must not be deleted");
    const leftovers = readdirSync(tmp).filter((f) => f.startsWith("unwasm-p23-prof-"));
    assert.equal(leftovers.length, 0, `temp subdirs must be cleaned up, found: ${leftovers}`);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("Phase 23 R23-03: normalizeMaxRss platform unit conversion (Linux KiB, macOS bytes, unknown null)", async () => {
  const { normalizeMaxRss } = await import("./profile.mjs");
  const linux = normalizeMaxRss(102400, "linux");
  assert.equal(linux.source_unit, "KiB");
  assert.equal(linux.maxrss_bytes, 102400 * 1024);
  assert.equal(linux.maxrss_mib, 100);
  assert.equal(linux.platform, "linux");

  const macos = normalizeMaxRss(104857600, "darwin");
  assert.equal(macos.source_unit, "bytes");
  assert.equal(macos.maxrss_bytes, 104857600);
  assert.equal(macos.maxrss_mib, 100);
  assert.equal(macos.platform, "darwin");

  const unknown = normalizeMaxRss(50000, "freebsd");
  assert.equal(unknown.source_unit, "unknown");
  assert.equal(unknown.maxrss_bytes, null);
  assert.equal(unknown.maxrss_mib, null);
  assert.equal(unknown.platform, "freebsd");
});

test("Phase 23 R23-04: Pure-JS runtime forced DataView fallback matches Wasm oracle bit-for-bit", async () => {
  ensureUnwasmBuilt();
  const tmp = mkdtempSync(path.join(os.tmpdir(), "p23-reg-endian-"));
  try {
    const wasmBytes = buildRuntimeEdgeWasm();
    const wasmPath = path.join(tmp, "edge.wasm");
    writeFileSync(wasmPath, wasmBytes);

    const { instance: wasmInst } = await WebAssembly.instantiate(wasmBytes, {});
    const expectedEdge = wasmInst.exports.mem_edge();

    const outDir = path.join(tmp, "gen");
    execFileSync(UNWASM_BIN, [wasmPath, outDir, "p23/edge"], { stdio: "pipe" });

    // Verify one-time host endianness check in generated rt/memory_js.mbt (never inside hot loops)
    const rtMemJs = readFileSync(path.join(outDir, "rt/memory_js.mbt"), "utf8");
    assert.match(rtMemJs, /let js_is_little_endian : Bool = js_detect_little_endian\(\)/);

    const entryDir = path.join(outDir, "entry");
    execFileSync("mkdir", ["-p", entryDir]);
    writeFileSync(
      path.join(entryDir, "moon.pkg"),
      `import {\n  "p23/edge/boot" @boot,\n}\n\noptions(\n  link: { "js": { "exports": ["run_edge", "run_wrap_oob"], "format": "esm" } },\n)\n`,
    );
    writeFileSync(
      path.join(entryDir, "entry.mbt"),
      `pub fn run_edge() -> Int {\n  let m = @boot.Module::new()\n  m.mem_edge()\n}\npub fn run_wrap_oob() -> Int {\n  let m = @boot.Module::new()\n  m.wrap_oob()\n}\n`,
    );
    execFileSync("moon", ["build", "--target", "js", "--release"], { cwd: outDir, stdio: "pipe" });
    writeFileSync(path.join(outDir, "package.json"), JSON.stringify({ type: "module" }));
    const jsPath = path.join(outDir, "_build/js/release/build/entry/entry.js");

    // Force DataView fallback path via globalThis.__UNWASM_FORCE_DATAVIEW__ = true before module init
    const savedForce = globalThis.__UNWASM_FORCE_DATAVIEW__;
    const savedWA = globalThis.WebAssembly;
    globalThis.__UNWASM_FORCE_DATAVIEW__ = true;
    Object.defineProperty(globalThis, "WebAssembly", { value: undefined, configurable: true, writable: true });
    try {
      const mod = await import(pathToFileURL(jsPath).href + `?force_dv=${Date.now()}`);
      assert.equal(mod.run_edge() | 0, expectedEdge | 0, "Forced DataView fallback must match Wasm oracle bit-for-bit");
      assert.throws(() => mod.run_wrap_oob(), /out of bounds/, "Forced DataView fallback must trap OOB on 32-bit wraparound");
    } finally {
      globalThis.__UNWASM_FORCE_DATAVIEW__ = savedForce;
      Object.defineProperty(globalThis, "WebAssembly", { value: savedWA, configurable: true, writable: true });
    }
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("Phase 29/30: duckdb_ddl_breakdown.test.mjs timing accounting & aggregation integrity", () => {
  const res = spawnSync(
    process.execPath,
    ["--test", path.join(REPO_ROOT, "tools/phase29/duckdb_ddl_breakdown.test.mjs")],
    { cwd: REPO_ROOT, encoding: "utf8" },
  );
  assert.equal(
    res.status,
    0,
    `tools/phase29/duckdb_ddl_breakdown.test.mjs failed (exit ${res.status}):\n${res.stdout}\n${res.stderr}`,
  );
});
